import Foundation
import Testing
@testable import agtermCore

/// Dispatcher coverage for `restore.mode` and the zmx group, kept out of the general dispatcher suite
/// because these turn on policy and inventory state rather than on target resolution.
@MainActor
struct ControlDispatcherZmxTests {
    private func dispatch(_ request: ControlRequest, _ actions: MockControlActions) async -> ControlResponse? {
        await ControlDispatcher(actions: actions).dispatch(request)
    }

    /// One refusal case: the request shape and the exact error it must produce before the host is called.
    struct KillRefusal {
        let target: String?
        let pane: String?
        let force: Bool
        let error: String
    }

    @Test(arguments: [
        KillRefusal(target: nil, pane: "left", force: true, error: "zmx.kill requires an explicit --target"),
        KillRefusal(target: "abc", pane: nil, force: true, error: "zmx.kill requires --pane left|right"),
        KillRefusal(target: "abc", pane: "scratch", force: true, error: "zmx.kill requires --pane left|right"),
        KillRefusal(target: "abc", pane: "left", force: false, error: "zmx.kill requires --force"),
    ])
    func zmxKillRefusesBeforeTheHostIsCalled(refusal: KillRefusal) async throws {
        let actions = MockControlActions()
        let args = ControlArgs(force: refusal.force ? true : nil, pane: refusal.pane)
        let request = ControlRequest(cmd: .zmxKill, target: refusal.target, args: args)

        let response = try #require(await dispatch(request, actions))
        #expect(!response.ok)
        #expect(response.error == refusal.error)
        // the refusal names no owner: the dispatcher cannot resolve one, the inventory can
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [("left", ZmxPaneRole.left), ("primary", .left), ("right", .right), ("split", .right)])
    func zmxKillPassesTheResolvedPaneToTheHost(spelling: String, role: ZmxPaneRole) async throws {
        let actions = MockControlActions()
        let args = ControlArgs(force: true, window: "w1", pane: spelling)
        let request = ControlRequest(cmd: .zmxKill, target: "abc", args: args)

        let response = try #require(await dispatch(request, actions))
        #expect(response.ok)
        #expect(actions.calls == [.zmxKill(target: "abc", window: "w1", pane: role)])
    }

    struct PinnedKill: Sendable {
        let target: String?
        let pane: String?
        let force: Bool
        let paneID: String?
    }

    @Test(arguments: [
        (PinnedKill(target: nil, pane: "left", force: true, paneID: "p1"), "zmx.kill.pane requires an explicit --target"),
        (PinnedKill(target: "abc", pane: nil, force: true, paneID: "p1"), "zmx.kill.pane requires --pane left|right"),
        (PinnedKill(target: "abc", pane: "left", force: false, paneID: "p1"), "zmx.kill.pane requires --force"),
        (PinnedKill(target: "abc", pane: "left", force: true, paneID: nil), "zmx.kill.pane requires --pane-id"),
        (PinnedKill(target: "abc", pane: "left", force: true, paneID: " "), "zmx.kill.pane requires --pane-id"),
    ])
    func zmxKillPaneRefusesBeforeTheHostIsCalled(kill: PinnedKill, error: String) async throws {
        let actions = MockControlActions()
        let args = ControlArgs(force: kill.force ? true : nil, pane: kill.pane, paneID: kill.paneID)

        let response = try #require(await dispatch(ControlRequest(cmd: .zmxKillPane, target: kill.target, args: args), actions))

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }

    // the unresolved-session message names the id, so a control character reaching it would be printed
    // to a terminal by agtermctl after JSON decoding
    @Test(arguments: ["s1\nrm -rf /", "s1\u{1B}[31m", "s1\u{7F}", "s 1"])
    func zmxAttachRefusesASessionCarryingControlCharactersOrEmbeddedWhitespace(_ session: String) async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .zmxAttach, target: session, args: ControlArgs(host: "buildbox")))

        #expect(response?.error == "invalid remote session")
        #expect(actions.calls.isEmpty, "it must refuse before the host is reached")
    }

    @Test func theWholeResponseCarriesTheStatusAndKeepsAFutureModeIntact() throws {
        let status = ControlRestoreStatus(configured: .live, requestedAtLaunch: .live, active: .live,
                                          unavailableReason: nil)
        let response = ControlResponse(ok: true, result: ControlResult(restore: status))
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: JSONEncoder().encode(response))
        #expect(decoded.result?.restore == status)

        let json = try #require(try JSONSerialization
            .jsonObject(with: JSONEncoder().encode(response)) as? [String: Any])
        let result = try #require(json["result"] as? [String: Any])
        let restore = try #require(result["restore"] as? [String: Any])
        #expect(restore["configured"] as? String == "live")
        #expect(restore["unavailableReason"] == nil, "an absent reason must be omitted, not null")

        // a future server's mode must reach a stale CLI intact, nested where a caller actually reads it,
        // rather than collapsing to `none` the way RestoreMode's own lossy decoder would
        let future = Data("""
        {"ok":true,"result":{"restore":{"configured":"mirrored","requestedAtLaunch":"live",\
        "active":"live","restartRequired":true}}}
        """.utf8)
        let fromFuture = try JSONDecoder().decode(ControlResponse.self, from: future)
        #expect(fromFuture.result?.restore?.configured == "mirrored")
    }

    @Test func resetRefusesWithoutForce() async throws {
        let actions = MockControlActions()

        let response = try #require(await dispatch(ControlRequest(cmd: .zmxReset), actions))

        #expect(!response.ok)
        #expect(response.error == "zmx.reset requires --force")
        #expect(actions.calls.isEmpty)
    }
}
