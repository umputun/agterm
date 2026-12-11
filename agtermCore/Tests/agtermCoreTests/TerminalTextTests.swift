import Testing
@testable import agtermCore

struct TerminalTextTests {
    @Test(arguments: 0..<0x20)
    func stripsEveryC0ControlCharacter(_ code: Int) {
        let scalar = Unicode.Scalar(code)!
        #expect(TerminalText.sanitized("a\(scalar)b") == "ab")
    }
}
