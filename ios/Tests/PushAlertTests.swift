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
}
