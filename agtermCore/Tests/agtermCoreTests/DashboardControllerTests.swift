import Foundation
import Testing
@testable import agtermCore

@MainActor
struct DashboardControllerTests {
    // pane-cell members: a plain session is one `.primary` cell; a split session is `.primary` + `.split`.
    private func primary(_ id: UUID) -> DashboardMember { DashboardMember(session: id, surface: .primary) }
    private func split(_ id: UUID) -> DashboardMember { DashboardMember(session: id, surface: .split) }

    @Test func reconcileDropsClosedMembersAndFixesHighlight() {
        let controller = DashboardController()
        let a = UUID(), b = UUID(), c = UUID()
        controller.open(members: [primary(a), primary(b), primary(c)], highlighted: primary(b))

        controller.reconcile(existing: [primary(a), primary(c)])
        #expect(controller.members == [primary(a), primary(c)])
        #expect(controller.highlighted == primary(a))

        controller.reconcile(existing: [primary(a), primary(c)])
        #expect(controller.highlighted == primary(a), "a no-op reconcile leaves state unchanged")
    }
}
