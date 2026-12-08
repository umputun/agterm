import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PhonePushTests {
    actor Relay {
        var alerts: [PhonePush.Alert] = []
        var answer: PhonePush.Answer = .sent

        func take(_ alert: PhonePush.Alert) -> PhonePush.Answer {
            alerts.append(alert)
            return answer
        }

        func answer(_ answer: PhonePush.Answer) { self.answer = answer }
    }

    @MainActor
    final class Settled {
        var count = 0
        private var awaited = 0

        func next() async -> Bool {
            awaited += 1
            var attempts = 0
            while count < awaited, attempts < 6000 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(5))
            }
            return count >= awaited
        }
    }

    @MainActor
    final class Gate {
        var waiting = 0
        private var opened = false

        func wait() async -> Bool {
            waiting += 1
            var attempts = 0
            while !opened, attempts < 6000 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(5))
            }
            return false
        }

        func open() { opened = true }
    }

    @MainActor
    final class Ticks {
        var waiting = 0
        private var released = 0
        private var resumed = 0

        func wait() async {
            waiting += 1
            let mine = waiting
            var attempts = 0
            while released < mine, attempts < 6000 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(5))
            }
            resumed += 1
        }

        func drain() async -> Bool {
            released = waiting
            var attempts = 0
            while resumed < waiting, attempts < 6000 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(5))
            }
            return resumed == waiting
        }

        func pass() async -> Bool {
            let target = waiting
            released = target
            var attempts = 0
            while waiting == target, attempts < 6000 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(5))
            }
            return waiting > target
        }
    }

    static let key = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI= agterm-phone"
    static let key2 = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBM5WeA4dtj5H4TbeSx+FRmhKUls9WK/PlvaiY8nGm3v48YqWoCW3ObHMW+/kQ2VYQT5aSH0epkUm2DkjKLIhEFQ= agterm-phone"

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("phone-push-\(UUID().uuidString)")
    let window = UUID()
    let relay = Relay()
    let settled = Settled()
    let host: AppStore
    let held = HeldQuestions { [start = Date()] in start }
    let push: PhonePush

    var phones: AuthorizedPhones { AuthorizedPhones(file: root.appendingPathComponent("authorized_keys")) }
    var book: PhonePushBook { PhonePushBook(file: root.appendingPathComponent("state/phone-push.json")) }

    init() throws {
        host = AppStore(persistence: PersistenceStore(directory: root.appendingPathComponent("store")), paneFinalizer: nil,
                        headless: false, askRegistry: AskRegistry())
        let relay = relay
        push = PhonePush(book: PhonePushBook(file: root.appendingPathComponent("state/phone-push.json")),
                         phones: AuthorizedPhones(file: root.appendingPathComponent("authorized_keys")),
                         hostName: "studio", send: { await relay.take($0) })
        host.heldQuestions = held
        host.mayHoldQuestion = { _, _ in true }
        use(push)
    }

    private func use(_ push: PhonePush) {
        push.held = held
        host.phonePush = push
        let window = window
        push.windowOf = { _ in window }
        push.paneQuiet = { _, _ in true }
        let settled = settled
        push.settled = { settled.count += 1 }
    }

    private func enroll(_ text: String = Self.key, registration: String = "reg_1") throws {
        _ = try phones.add(try PhoneKey.parse(text), name: "Pocket")
        try book.set(registration, for: try PhoneKey.parse(text), phones: phones)
    }

    private func session(_ name: String = "build") throws -> Session {
        let session = try #require(host.addSession(toWorkspace: host.addWorkspace(name: "work").id, cwd: "/tmp"))
        session.customName = name
        return session
    }

    private func ask() -> PendingAsk {
        var ask = PendingAsk(id: UUID().uuidString, title: "where?", buttons: [ControlAskButton(id: "send", label: "Send")],
                             form: .choices(AskChoiceForm(choices: [ControlAskChoice(id: "0", label: "Mac")], other: nil)))
        ask.deadline = Date().addingTimeInterval(180)
        return ask
    }

    private func hold(_ ask: PendingAsk, in session: Session, pane: UUID? = nil) {
        _ = host.openAgentAsk(ask, in: session, pane: pane ?? session.paneIdentity, token: nil, window: window)
    }

    private func block(_ session: Session, pane: StatusPane = .left) {
        host.applyControlStatus(AgentIndicator(status: .blocked, statusPane: pane), forSession: session.id)
    }

    @Test func aHoldAlertsTheEnrolledPhonesOnceWithTheQuestion() async throws {
        try enroll()
        let session = try session()
        let pending = ask()
        hold(pending, in: session)
        block(session)
        #expect(await settled.next())

        let alerts = await relay.alerts
        #expect(alerts.count == 1)
        let alert = try #require(alerts.first)
        #expect(alert.registration == "reg_1")
        #expect(alert.hostName == "studio")
        #expect(alert.sessionName == session.displayName)
        #expect(alert.window == window.uuidString.lowercased())
        #expect(alert.session == session.id.uuidString.lowercased())
        #expect(alert.pane == session.paneIdentity.uuidString.lowercased())
        #expect(alert.question == pending.id)
        #expect((170...180).contains(alert.expiresIn))
    }

    @Test func aBlockedStatusAloneAlertsOnceWithNoQuestion() async throws {
        try enroll()
        let session = try session()
        block(session)
        block(session)
        #expect(await settled.next())

        let alerts = await relay.alerts
        #expect(alerts.count == 1)
        #expect(alerts.first?.question == nil)
        #expect(alerts.first?.expiresIn == PhonePush.blockedLife)
    }

    @Test func theSplitPanesHoldInTheSameEpisodeSendsNothingMore() async throws {
        try enroll()
        let session = try session()
        host.toggleSplit(session.id)
        let split = try #require(session.splitPaneIdentity)
        hold(ask(), in: session)
        #expect(await settled.next())
        hold(ask(), in: session, pane: split)
        block(session, pane: .right)
        let other = try self.session("other")
        block(other)
        #expect(await settled.next())

        #expect(await relay.alerts.map(\.session) == [session.id, other.id].map { $0.uuidString.lowercased() })
    }

    @Test func anEpisodeEndsWhenTheStatusLeavesBlockedAndNoHoldRemains() async throws {
        try enroll()
        let session = try session()
        let pending = ask()
        hold(pending, in: session)
        #expect(await settled.next())
        block(session)
        host.setAgentIndicator(AgentIndicator(status: .active), forSession: session.id)
        block(session)
        #expect(await relay.alerts.count == 1)

        #expect(held.answer(pending.id, button: "send", text: nil, selected: ["0"]) == .accepted)
        block(session)
        #expect(await relay.alerts.count == 1)
        host.setAgentIndicator(AgentIndicator(status: .active), forSession: session.id)
        block(session)
        #expect(await settled.next())
        #expect(await relay.alerts.count == 2)
    }

    @Test func clearStatusEndsABlockedEpisode() async throws {
        try enroll()
        let session = try session()
        block(session)
        #expect(await settled.next())
        host.clearStatus(session.id)
        block(session)
        #expect(await settled.next())
        #expect(await relay.alerts.count == 2)
    }

    @Test func aBlockedSessionThatLeftTheStoreAlertsAgainWhenUndoBringsItBack() async throws {
        try enroll()
        let session = try session()
        block(session)
        #expect(await settled.next())
        #expect(host.softCloseSession(session.id))
        #expect(host.undoPendingClose())

        block(session)

        #expect(await settled.next())
        #expect(await relay.alerts.count == 2)
    }

    private func macInUse(_ ticks: Ticks) -> () -> Void {
        var inUse = true
        push.away = { !inUse }
        push.pause = { _ in await ticks.wait() }
        return { inUse = false }
    }

    @Test func aBlockWhileAMacIsInUseAlertsOnceNoMacIs() async throws {
        try enroll()
        let ticks = Ticks()
        let leave = macInUse(ticks)
        let session = try session()
        block(session)
        block(session)
        #expect(await ticks.pass())
        #expect(await relay.alerts.isEmpty)

        leave()
        _ = await ticks.pass()
        #expect(await settled.next())
        let alerts = await relay.alerts
        #expect(alerts.count == 1)
        #expect(alerts.first?.session == session.id.uuidString.lowercased())
        #expect(alerts.first?.question == nil)
    }

    @Test func aHoldWhileAMacIsInUseAlertsWithItsQuestionOnceNoMacIs() async throws {
        try enroll()
        let ticks = Ticks()
        let leave = macInUse(ticks)
        let session = try session()
        let pending = ask()
        hold(pending, in: session)
        #expect(await ticks.pass())

        leave()
        _ = await ticks.pass()
        #expect(await settled.next())
        #expect(await relay.alerts.map(\.question) == [pending.id])
    }

    @Test func anEpisodeThatEndsWhileAMacIsInUseNeverAlerts() async throws {
        try enroll()
        let ticks = Ticks()
        let leave = macInUse(ticks)
        let (ended, waiting) = (try session("ended"), try session("waiting"))
        block(ended)
        block(waiting)
        #expect(await ticks.pass())
        host.setAgentIndicator(AgentIndicator(status: .idle), forSession: ended.id)

        leave()
        #expect(await ticks.pass())
        #expect(await settled.next())
        #expect(await relay.alerts.map(\.sessionName) == [waiting.displayName])
    }

    @Test func aHeldBackAlertStillChecksThePaneWhenNoMacIsInUse() async throws {
        try enroll()
        let ticks = Ticks()
        let leave = macInUse(ticks)
        let session = try session()
        block(session)
        #expect(await ticks.pass())
        #expect(held.open(viewer: "phone-1", pane: session.paneIdentity))

        leave()
        _ = await ticks.pass()
        #expect(await settled.next())
        #expect(await relay.alerts.isEmpty)
    }

    @Test func aHeldBackBlockNowShownOnlyInTheScratchPaneSendsNothing() async throws {
        try enroll()
        let ticks = Ticks()
        let leave = macInUse(ticks)
        let (scratched, other) = (try session("scratched"), try session("other"))
        block(scratched)
        block(scratched, pane: .scratch)
        block(other)
        #expect(await ticks.pass())

        leave()
        _ = await ticks.pass()
        #expect(await settled.next())
        #expect(await settled.next())
        #expect(await relay.alerts.map(\.sessionName) == [other.displayName])
    }

    @Test func anAlertHeldBackAfterTheWatchStoppedGoesOnceNoMacIsInUse() async throws {
        try enroll()
        let ticks = Ticks()
        var inUse = true
        push.away = { !inUse }
        push.pause = { _ in await ticks.wait() }
        let (first, second) = (try session("first"), try session("second"))
        block(first)
        #expect(await ticks.pass())
        inUse = false
        #expect(await ticks.pass())
        #expect(await settled.next())
        #expect(await ticks.drain())

        inUse = true
        block(second)
        #expect(await ticks.pass())
        inUse = false
        #expect(await ticks.pass())
        #expect(await settled.next())
        #expect(await relay.alerts.map(\.sessionName) == [first.displayName, second.displayName])
    }

    @Test func aHeldBackBlockAlertsThePaneBlockedOnceNoMacIsInUse() async throws {
        try enroll()
        let ticks = Ticks()
        let leave = macInUse(ticks)
        let session = try session()
        host.toggleSplit(session.id)
        let split = try #require(session.splitPaneIdentity)
        block(session)
        block(session, pane: .right)
        #expect(await ticks.pass())

        leave()
        _ = await ticks.pass()
        #expect(await settled.next())
        #expect(await relay.alerts.map(\.pane) == [split.uuidString.lowercased()])
    }

    @Test(arguments: [true, false])
    func aMacInUseByTheTimeThePaneIsCheckedHoldsTheAlertBack(viewingThePane: Bool) async throws {
        try enroll()
        let ticks = Ticks()
        var (inUse, checked) = (false, false)
        push.away = { !inUse }
        push.pause = { _ in await ticks.wait() }
        push.paneQuiet = { _, _ in
            if checked { return true }
            (inUse, checked) = (true, true)
            return !viewingThePane
        }
        block(try session())
        #expect(await ticks.pass())
        #expect(await relay.alerts.isEmpty)

        inUse = false
        _ = await ticks.pass()
        #expect(await settled.next())
        #expect(await relay.alerts.count == 1)
    }

    @Test func moreHeldBackAlertsThanCanGoAtOnceAllGoOnceNoMacIsInUse() async throws {
        try enroll()
        let ticks = Ticks()
        let leave = macInUse(ticks)
        for index in 0...PhonePush.inFlightLimit { block(try session("s\(index)")) }
        #expect(await ticks.pass())

        leave()
        #expect(await ticks.pass())
        for _ in 0..<PhonePush.inFlightLimit { #expect(await settled.next()) }
        #expect(await ticks.pass())
        #expect(await settled.next())
        #expect(await relay.alerts.count == PhonePush.inFlightLimit + 1)
    }

    @Test func aViewedPaneOrOneAPhoneHasOpenSendsNothing() async throws {
        try enroll()
        let viewed = try session("viewed")
        push.paneQuiet = { _, _ in false }
        block(viewed)
        #expect(await settled.next())
        push.paneQuiet = { _, _ in true }

        let open = try session("open")
        #expect(held.open(viewer: "phone-1", pane: open.paneIdentity))
        block(open)
        #expect(await settled.next())
        #expect(await relay.alerts.isEmpty)
    }

    @Test func aPaneOpenedWhileTheViewCheckRunsSendsNothing() async throws {
        try enroll()
        let session = try session()
        push.paneQuiet = { [held] _, pane in
            _ = held.open(viewer: "phone-1", pane: pane)
            return true
        }
        block(session)
        #expect(await settled.next())
        #expect(await relay.alerts.isEmpty)
    }

    @Test func anEpisodeThatEndedDuringTheViewCheckSendsNothing() async throws {
        try enroll()
        let session = try session()
        let host = host
        push.paneQuiet = { id, _ in
            host.setAgentIndicator(AgentIndicator(status: .idle), forSession: id)
            return true
        }
        block(session)
        #expect(await settled.next())
        #expect(await relay.alerts.isEmpty)
    }

    @Test func aMirroredScratchOrUnknownPaneSendsNothing() async throws {
        try enroll()
        let mirrored = try session("mirrored")
        host.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [:], presentationVersion: 1), forSession: mirrored.id)
        host.applyRemoteStatus(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil, changedAt: nil),
                               forSession: mirrored.id)
        block(mirrored)
        host.notePhoneWaiting(try session("stray"), pane: UUID(), blocked: true)
        let sentinel = try session("sentinel")
        block(sentinel)
        #expect(await settled.next())
        #expect(await relay.alerts.map(\.sessionName) == [sentinel.displayName])
    }

    @Test func theAlertNamesTheHeldQuestionsPane() async throws {
        try enroll()
        let session = try session()
        host.toggleSplit(session.id)
        let split = try #require(session.splitPaneIdentity)
        block(session)
        let pending = ask()
        _ = held.hold(pending, session: session.id, pane: split, window: window)
        #expect(await settled.next())
        let alert = try #require(await relay.alerts.first)
        #expect(alert.pane == split.uuidString.lowercased())
        #expect(alert.question == pending.id)
    }

    @Test func aHoldOnAnotherPaneDuringTheViewCheckSendsNothing() async throws {
        try enroll()
        let session = try session()
        host.toggleSplit(session.id)
        let split = try #require(session.splitPaneIdentity)
        let (held, window, pending) = (held, window, ask())
        push.paneQuiet = { id, _ in
            _ = held.hold(pending, session: id, pane: split, window: window)
            return true
        }
        block(session)
        #expect(await settled.next())
        #expect(await relay.alerts.isEmpty)
    }

    @Test func anEndedSessionOrAnExpiredHoldSendsNothing() async throws {
        try enroll()
        let ended = try session("ended")
        ended.ended = true
        block(ended)
        let expired = try session("expired")
        var stale = ask()
        stale.deadline = Date().addingTimeInterval(-1)
        _ = held.hold(stale, session: expired.id, pane: expired.paneIdentity, window: window)
        block(expired)
        #expect(await settled.next())
        let sentinel = try session("sentinel")
        block(sentinel)
        #expect(await settled.next())
        #expect(await relay.alerts.map(\.sessionName) == [sentinel.displayName])
    }

    @Test func viewChecksInFlightAreBounded() async throws {
        try enroll()
        let gate = Gate()
        push.paneQuiet = { _, _ in await gate.wait() }
        for index in 0...PhonePush.inFlightLimit { block(try session("s\(index)")) }
        var attempts = 0
        while gate.waiting < PhonePush.inFlightLimit, attempts < 6000 {
            attempts += 1
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(gate.waiting == PhonePush.inFlightLimit)
        gate.open()
        for _ in 0..<PhonePush.inFlightLimit { #expect(await settled.next()) }
        #expect(await relay.alerts.isEmpty)
    }

    @Test func aRegistrationClearedWhileAnEarlierSendWaitsIsNotSent() async throws {
        try enroll()
        try enroll(Self.key2, registration: "reg_2")
        let (relay, book) = (relay, book)
        let keys = [try PhoneKey.parse(Self.key).base64, try PhoneKey.parse(Self.key2).base64]
        use(PhonePush(book: book, phones: phones, hostName: "studio", send: { alert in
            for key in keys { try? book.clear(key, sent: alert.registration == "reg_1" ? "reg_2" : "reg_1") }
            return await relay.take(alert)
        }))
        block(try session())
        #expect(await settled.next())
        #expect(await relay.alerts.count == 1)
    }

    @Test func noEnrolledPhoneSendsNothing() async throws {
        _ = try phones.add(try PhoneKey.parse(Self.key), name: "Pocket")
        block(try session())
        #expect(await settled.next())
        #expect(await relay.alerts.isEmpty)
    }

    @Test func anUnregisteredAnswerDropsOnlyThatRegistration() async throws {
        try enroll()
        try enroll(Self.key2, registration: "reg_2")
        await relay.answer(.unregistered)
        block(try session())
        #expect(await settled.next())
        #expect(Set(await relay.alerts.map(\.registration)) == ["reg_1", "reg_2"])
        #expect(try book.entries().isEmpty)
    }

    @Test func aLateUnregisteredAnswerKeepsANewerRegistration() throws {
        try enroll(registration: "reg_old")
        let phoneKey = try PhoneKey.parse(Self.key)
        try book.set("reg_new", for: phoneKey, phones: phones)
        try book.clear(phoneKey.base64, sent: "reg_old")
        #expect(try book.entries() == [phoneKey.base64: "reg_new"])
    }

    @Test func theBookRefusesAnUnpairedKeyAndAMalformedRegistration() throws {
        _ = try phones.add(try PhoneKey.parse(Self.key), name: "Pocket")
        #expect(throws: PhonePushBook.Failure.unknownPhone) { try book.set("reg", for: try PhoneKey.parse(Self.key2), phones: phones) }
        #expect(throws: PhonePushBook.Failure.malformedRegistration) {
            try book.set("a b", for: try PhoneKey.parse(Self.key), phones: phones)
        }
        #expect(throws: PhonePushBook.Failure.malformedRegistration) {
            try book.set(String(repeating: "a", count: PhonePushBook.registrationLimit + 1), for: try PhoneKey.parse(Self.key), phones: phones)
        }
        #expect(try book.entries().isEmpty)
    }

    @Test func reconcileDropsARemovedPhonesRegistrationAndTheFileStaysPrivate() throws {
        try enroll()
        try enroll(Self.key2, registration: "reg_2")
        let removed = try #require(try phones.list().first)
        _ = try phones.remove(removed.id)
        let kept = try book.reconciled(phones: phones)
        #expect(kept.count == 1)
        #expect(try book.entries() == kept)
        let mode = try FileManager.default.attributesOfItem(atPath: book.file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func theStandardBookFollowsTheStateDirectory() {
        let book = PhonePushBook.standard(environment: [DebugStateDirectory.environmentKey: "/tmp/agd"])
        #expect(book.file.path == "/tmp/agd/phone-push.json")
    }

    @Test(arguments: [("build", "build"), ("a\tb\nc", "a b c"), ("", "agterm"), (String(repeating: "é", count: 70), String(repeating: "é", count: 64))])
    func namesAreClippedToFitTheRelay(_ name: String, _ expected: String) {
        #expect(PhonePush.clipped(name) == expected)
    }
}
