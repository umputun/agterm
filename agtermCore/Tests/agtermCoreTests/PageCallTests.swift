import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PageCallTests {
    private nonisolated static let page = "550e8400-e29b-41d4-a716-446655440000"

    private func decoded(_ json: String) throws -> ControlRequest {
        try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))
    }

    private nonisolated static func nested(_ depth: Int) -> String {
        String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    }

    @Test func applicationFieldsStayInsideParams() async throws {
        let actions = MockControlActions()
        let request = try decoded(#"""
        {"cmd":"session.overlay.call","target":"\#(Self.page)","args":{"method":"comments.reply","params":
        {"window":"W2","targets":["S1"],"opID":"op","n":[1,1.5,9007199254740993,18446744073709551615,true,null,{"a":"\"\n"}]}}}
        """#)

        #expect(request.args?.window == nil && request.args?.targets == nil && request.args?.opID == nil)
        #expect(await ControlDispatcher(actions: actions).dispatch(request)?.ok == true)
        let values: [ControlJSON] = [.integer(1), .number(1.5), .integer(9_007_199_254_740_993), .unsigned(.max), .bool(true), .null,
                                     .object(["a": .string("\"\n")])]
        #expect(actions.pageCalls == [PageCall(pageID: try #require(UUID(uuidString: Self.page)), method: "comments.reply", params: [
            "window": .string("W2"), "targets": .array([.string("S1")]), "opID": .string("op"), "n": .array(values),
        ])])
    }

    @Test(arguments: [#"{"method":"a.b"}"#, #"{"method":"a.b","params":null}"#, #"{"method":"a.b","params":{}}"#])
    func missingOrNullParamsGiveTheHandlerAnEmptyObject(_ args: String) async throws {
        let actions = MockControlActions()
        let request = try decoded(#"{"cmd":"session.overlay.call","target":"\#(Self.page)","args":\#(args)}"#)
        #expect(await ControlDispatcher(actions: actions).dispatch(request)?.ok == true)
        #expect(actions.pageCalls.map(\.params) == [[:]])
    }

    @Test(arguments: [
        #""target":"\#(page)","args":{"method":"a.b","window":"W1"}"#,
        #""target":"\#(page)","args":{"method":"a.b","window":null}"#,
        #""target":"\#(page)","args":{"method":"a.b","opID":"op","epoch":"e"}"#,
        #""target":"\#(page)","args":{"method":"a.b","opID":null}"#,
        #""target":"\#(page)","args":{"method":"a.b","targets":["S1"]}"#,
        #""target":"\#(page)","args":{"method":"a.b","unknown":1}"#,
        #""target":"\#(page)","args":{"method":"a.b"},"window":null"#,
        #""target":"\#(page)","args":{"method":"a.b","params":false}"#,
        #""target":"\#(page)","args":{"method":"a.b","params":[]}"#,
        #""target":"\#(page)","args":{"method":"a.b","params":{"n":\#(nested(200))}}"#,
        #""target":"\#(page)","args":{"method":7}"#,
        #""target":"\#(page)","args":{"method":"a.b.c"}"#,
        #""target":"\#(page)","args":null"#,
        #""target":"\#(page)""#,
        #""target":"active","args":{"method":"a.b"}"#,
        #""target":"550e8400","args":{"method":"a.b"}"#,
        #""target":null,"args":{"method":"a.b"}"#,
        #""args":{"method":"a.b"}"#,
    ])
    func aRefusedEnvelopeReachesNoRouteAndNoPage(_ fields: String) async throws {
        let actions = MockControlActions()
        let request = try decoded(#"{"cmd":"session.overlay.call",\#(fields)}"#)

        #expect(request.args?.window == nil && request.args?.opID == nil && request.args?.targets == nil)
        let response = try #require(await ControlDispatcher(actions: actions).dispatch(request))
        #expect(response.code == .invalidArgs)
        #expect(!response.refusesUnknown(.sessionOverlayCall))
        #expect(actions.pageCalls.isEmpty)
    }

    @Test func aRequestBuiltInProcessMeetsTheSameRefusal() async {
        let actions = MockControlActions()
        var args = ControlArgs(window: "W1")
        args.method = "a.b"
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionOverlayCall, target: Self.page, args: args))
        #expect(response?.code == .invalidArgs)
        #expect(actions.pageCalls.isEmpty)
    }

    @Test(arguments: [
        (PageCallOutcome.value(.null), #"{"ok":true,"result":{"value":null}}"#),
        (.value(.bool(false)), #"{"ok":true,"result":{"value":false}}"#),
        (.value(.object(["ok": .bool(false)])), #"{"ok":true,"result":{"value":{"ok":false}}}"#),
        (.failure(.timeout, "late"), #"{"code":"timeout","error":"late","ok":false}"#),
    ])
    func outcomesKeepNullAndFailuresApart(_ outcome: PageCallOutcome, _ line: String) async throws {
        let actions = MockControlActions()
        actions.nextPageCall = outcome
        let request = try decoded(#"{"cmd":"session.overlay.call","target":"\#(Self.page)","args":{"method":"a.b"}}"#)
        let response = try #require(await ControlDispatcher(actions: actions).dispatch(request))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        #expect(String(decoding: try encoder.encode(response), as: UTF8.self) == line)
        #expect(try JSONDecoder().decode(ControlResponse.self, from: Data(line.utf8)) == response)
    }

    @Test func aNonFiniteAnswerFailsTheCall() async throws {
        let actions = MockControlActions()
        actions.nextPageCall = .value(.array([.number(.nan)]))
        let request = try decoded(#"{"cmd":"session.overlay.call","target":"\#(Self.page)","args":{"method":"a.b"}}"#)
        let response = try #require(await ControlDispatcher(actions: actions).dispatch(request))
        #expect(!response.ok)
        #expect(response.code == .failed)
    }

    @Test func theDeepestAcceptedValueSurvivesBothDirections() async throws {
        let actions = MockControlActions()
        let nestedParam = (1..<(ControlJSON.maxDepth - 1)).reduce(ControlJSON.array([])) { value, _ in .array([value]) }
        let deep = ControlJSON.array([nestedParam])
        actions.nextPageCall = .value(deep)
        let params = #"{"n":\#(Self.nested(ControlJSON.maxDepth - 1))}"#
        let request = try decoded(#"{"cmd":"session.overlay.call","target":"\#(Self.page)","args":{"method":"a.b","params":\#(params)}}"#)
        let response = try #require(await ControlDispatcher(actions: actions).dispatch(request))
        #expect(actions.pageCalls.first?.params["n"] == nestedParam)
        #expect(response.result?.value == deep)
        let line = #"{"ok":true,"result":{"value":\#(Self.nested(ControlJSON.maxDepth))}}"#
        #expect(try JSONDecoder().decode(ControlResponse.self, from: Data(line.utf8)).result?.value == deep)
    }

    @Test func aReplyWithoutAValueIsNotNull() throws {
        #expect(try JSONDecoder().decode(ControlResponse.self, from: Data(#"{"ok":true,"result":{}}"#.utf8)).result?.value == nil)
        #expect(try JSONDecoder().decode(ControlResponse.self, from: Data(#"{"ok":false,"code":"later_code"}"#.utf8)).code?.rawValue == "later_code")
    }
}
