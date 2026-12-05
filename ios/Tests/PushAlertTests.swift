import agtermCore
import Foundation
import Testing
@testable import agterm

struct PushAlertTests {
    typealias Make = CatalogFixture
    static let host = UUID(), window = UUID(), session = UUID(), pane = UUID()

    static func payload(question: String? = nil) -> [AnyHashable: Any] {
        var info: [AnyHashable: Any] = ["aps": ["alert": ["body": "studio: build needs you"]], "host": host.uuidString.lowercased(),
                                        "window": window.uuidString.lowercased(), "session": session.uuidString.lowercased(),
                                        "pane": pane.uuidString.lowercased()]
        info["question"] = question
        return info
    }

    @Test func theRelaysPayloadParsesWithItsLowercasedIds() throws {
        let alert = try #require(PushAlert(Self.payload(question: "q1")))
        #expect(alert == PushAlert(host: Self.host, window: Self.window, session: Self.session, pane: Self.pane, question: "q1"))
        #expect(PushAlert(Self.payload())?.question == nil)
    }

    @Test(arguments: ["host", "window", "session", "pane"])
    func aPayloadWithoutAnIdIsNotAnAlert(_ key: String) {
        var info = Self.payload()
        info[key] = nil
        #expect(PushAlert(info) == nil)
        info[key] = "not-a-uuid"
        #expect(PushAlert(info) == nil)
    }

    @MainActor
    static func row(question: String? = nil, ended: Bool = false) -> SessionList.Row {
        var session = Make.session("build", id: Self.session, status: .blocked, ended: ended)
        if let question {
            let book = HeldQuestions()
            book.hold(PendingAsk(id: question, title: "Pick", buttons: [ControlAskButton(id: "send", label: "Send")]),
                      session: session.id, pane: pane, window: window)
            session.fields.question = book.catalogQuestion(forSession: session.id)
        }
        return SessionList.row(session, window: window)
    }

    @MainActor @Test func aTapOpensTheHeldQuestionTheSessionOrStaysOnTheList() {
        let plain = PushAlert(host: Self.host, window: Self.window, session: Self.session, pane: Self.pane)
        let asking = PushAlert(host: Self.host, window: Self.window, session: Self.session, pane: Self.pane, question: "q1")

        #expect(plain.target(nil) == .list)
        #expect(plain.target(Self.row(ended: true)) == .list)
        #expect(plain.target(Self.row()) == .session)
        #expect(asking.target(Self.row()) == .list)
        let held = Self.row(question: "q1")
        #expect(asking.target(held) == .question(held))
        #expect(asking.target(Self.row(question: "q2")) == .list)
        #expect(plain.target(held) == .question(held))
    }

    @Test func onlyAMacAlertNamesTheCatalogWindow() {
        let alert = PushAlert(host: Self.host, window: Self.window, session: Self.session, pane: Self.pane)
        #expect(alert.catalogWindow(.mac) == Self.window)
        #expect(alert.catalogWindow(.server) == nil)
    }

    @Test func aFreshCatalogSettlesTheDeliveredAlertsOfItsWindowThatNoLongerWait() {
        let other = UUID()
        func alert(host: UUID = Self.host, window: UUID = Self.window, session: UUID) -> PushAlert {
            PushAlert(host: host, window: window, session: session, pane: Self.pane)
        }
        let delivered = [(id: "waiting", alert: alert(session: Self.session)), (id: "done", alert: alert(session: other)),
                         (id: "other-window", alert: alert(window: UUID(), session: other)),
                         (id: "other-host", alert: alert(host: UUID(), session: other))]

        #expect(PushAlert.settled(delivered, host: Self.host, window: Self.window, kind: .mac, waiting: [Self.session]) == ["done"])
        #expect(PushAlert.settled(delivered, host: Self.host, window: nil, kind: .server, waiting: [Self.session])
                == ["done", "other-window"])
    }

    @Test func aMacWindowListNamesTheDeliveredAlertsOfItsHostsUnlistedWindows() {
        let gone = UUID()
        let delivered = [(id: "listed", alert: PushAlert(host: Self.host, window: Self.window, session: Self.session, pane: Self.pane)),
                         (id: "closed", alert: PushAlert(host: Self.host, window: gone, session: Self.session, pane: Self.pane)),
                         (id: "other-host", alert: PushAlert(host: UUID(), window: gone, session: Self.session, pane: Self.pane))]

        #expect(PushAlert.unlisted(delivered, host: Self.host, windows: [Self.window]) == ["closed"])
        #expect(PushAlert.unlisted(delivered, host: Self.host, windows: [Self.window, gone]).isEmpty)
    }
}
