import Testing
@testable import agtermCore

struct ShellEscapeTests {
    @Test func escapesShellMetacharacters() {
        #expect(ShellEscape.path("a&b;c|d$e") == "a\\&b\\;c\\|d\\$e")
    }

    @Test func escapesNewlinesSoADroppedNameCannotInjectACommand() {
        // unescaped, the rest of the name would submit as a shell command via inject(text:).
        #expect(ShellEscape.path("report.txt\ndate") == "report.txt\\\ndate")
        #expect(ShellEscape.path("a\rb") == "a\\\rb")
        #expect(ShellEscape.path("a\r\nb") == "a\\\r\\\nb")
    }
}
