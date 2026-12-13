import ElisBridge
import Foundation
import Testing

private func status(_ input: String) -> NSObject? {
    guard let pointer = elisCodexTitleStatus(input) else { return nil }
    defer { free(pointer) }
    return (try? JSONSerialization.jsonObject(with: Data(String(cString: pointer).utf8), options: .fragmentsAllowed)) as? NSObject
}

private func json(_ text: String) -> NSObject? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) as? NSObject
}

@Suite struct CodexTitleBridgeTests {
    @Test func transitions() {
        #expect(status(#"{"title":"⠋ work","previous":"ready"}"#)
            == json(#"{"state":"working","status":{"status":"active","blink":true,"autoReset":false}}"#))
        #expect(status(#"{"title":"[ ! ] Action Required | work","previous":"working"}"#)
            == json(#"{"state":"blocked","status":{"status":"blocked","blink":false,"autoReset":false}}"#))
        #expect(status(#"{"title":"work","previous":"working"}"#)
            == json(#"{"state":"ready","status":{"status":"completed","blink":false,"autoReset":true}}"#))
        #expect(status(#"{"title":"work"}"#) == json(#"{"state":"ready","status":null}"#))
        #expect(status(#"{"title":"⠙ work","previous":"working"}"#) == json(#"{"state":"working","status":null}"#))
        #expect(status("nonsense") == json("null"))
    }
}
