import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PhonePushTests {
    actor Relay {
        var alerts: [PhonePush.Alert] = []
        var answer: PhonePush.Answer = .sent
        private var holding = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func take(_ alert: PhonePush.Alert) async -> PhonePush.Answer {
            alerts.append(alert)
            if holding, alerts.count == 1 { await withCheckedContinuation { held.append($0) } }
            return answer
        }

        func answer(_ answer: PhonePush.Answer) { self.answer = answer }

        func hold() { holding = true }

        func release() {
            holding = false
            held.forEach { $0.resume() }
            held = []
        }

        func taken(_ count: Int) async -> Bool {
            var attempts = 0
            while alerts.count < count, attempts < 6000 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(5))
            }
            return alerts.count >= count
        }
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

    final class Clock: @unchecked Sendable {
        var now = Date()
    }

    static let key = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI= agterm-phone"
    static let key2 = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBM5WeA4dtj5H4TbeSx+FRmhKUls9WK/PlvaiY8nGm3v48YqWoCW3ObHMW+/kQ2VYQT5aSH0epkUm2DkjKLIhEFQ= agterm-phone"

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("phone-push-\(UUID().uuidString)")
    let window = UUID()
    let relay = Relay()
    let settled = Settled()
    let clock = Clock()
    let host: AppStore
    let held = HeldQuestions { [start = Date()] in start }
    let push: PhonePush

    var phones: AuthorizedPhones { AuthorizedPhones(file: root.appendingPathComponent("authorized_keys")) }
    var book: PhonePushBook { PhonePushBook(file: root.appendingPathComponent("state/phone-push.json")) }

    init() throws {
        host = AppStore(persistence: PersistenceStore(directory: root.appendingPathComponent("store")), paneFinalizer: nil,
                        headless: false, askRegistry: AskRegistry())
        let (relay, clock) = (relay, clock)
        push = PhonePush(book: PhonePushBook(file: root.appendingPathComponent("state/phone-push.json")),
                         phones: AuthorizedPhones(file: root.appendingPathComponent("authorized_keys")),
                         hostName: "studio", now: { clock.now }, send: { await relay.take($0) })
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
        ask.deadline = clock.now.addingTimeInterval(180)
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
        clock.now += PhonePush.repeatQuiet
        block(session)
        #expect(await settled.next())
        #expect(await relay.alerts.count == 2)
    }

    // a session flipping blocked and back sounded the phone on every flip
    @Test func aRepeatEpisodeStaysQuietUnlessItHoldsANewQuestion() async throws {
        try enroll()
        let session = try session()
        block(session)
        #expect(await settled.next())
        host.setAgentIndicator(AgentIndicator(status: .active), forSession: session.id)
        block(session)
        #expect(await settled.next())
        #expect(await relay.alerts.count == 1)

        let pending = ask()
        hold(pending, in: session)
        #expect(await settled.next())
        #expect(await relay.alerts.map(\.question) == [nil, pending.id])
    }

    @Test func aFlipWhileTheAlertIsStillSendingStaysQuiet() async throws {
        try enroll()
        await relay.hold()
        let session = try session()
        block(session)
        #expect(await relay.taken(1))
        host.setAgentIndicator(AgentIndicator(status: .active), forSession: session.id)
        block(session)
        #expect(await settled.next())
        await relay.release()
        #expect(await settled.next())
        #expect(await relay.alerts.count == 1)
    }

    @Test func anAlertNoPhoneTookLeavesTheNextEpisodeLoud() async throws {
        try enroll()
        await relay.answer(.failed)
        let session = try session()
        block(session)
        #expect(await settled.next())
        await relay.answer(.sent)
        host.setAgentIndicator(AgentIndicator(status: .active), forSession: session.id)
        block(session)
        #expect(await settled.next())
        #expect(await relay.alerts.count == 2)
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

    @Test(arguments: [false, true])
    func aLiveBlockAQuietSnoozeParkedSendsNoPushAfterItsUnsnooze(snoozedFirst: Bool) async throws {
        try enroll()
        let ticks = Ticks()
        var inUse = true
        push.away = { !inUse }
        push.pause = { _ in await ticks.wait() }
        let (parked, sentinel) = (try session("parked"), try session("sentinel"))
        let until = clock.now.addingTimeInterval(3600)
        if snoozedFirst { #expect(host.snooze([parked.id], until: until, mode: .quiet)) }
        block(parked)
        if !snoozedFirst { #expect(host.snooze([parked.id], until: until, mode: .quiet)) }
        #expect(host.unsnooze([parked.id]))
        block(sentinel)
        #expect(await ticks.pass())
        inUse = false
        #expect(await ticks.pass())
        #expect(await settled.next())
        #expect(await ticks.drain())
        #expect(await relay.alerts.map(\.sessionName) == [sentinel.displayName])
    }

    @Test func aLateUnregisteredAnswerKeepsANewerRegistration() throws {
        try enroll(registration: "reg_old")
        let phoneKey = try PhoneKey.parse(Self.key)
        try book.set("reg_new", for: phoneKey, phones: phones)
        try book.clear(phoneKey.base64, sent: "reg_old")
        #expect(try book.entries() == [phoneKey.base64: "reg_new"])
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
}
