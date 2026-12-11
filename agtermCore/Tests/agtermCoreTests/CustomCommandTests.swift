import Foundation
import Testing
@testable import agtermCore

struct CustomCommandTests {
    @Test func expandDoesNotReSubstituteTokenInsideAValue() {
        // the single-pass scan never re-substitutes replaced text, so a value cannot inject a token.
        let ctx = CommandContext(selection: "{AGT_SOCKET}", socket: "/tmp/agt.sock")
        #expect(ctx.expand("echo {AGT_SELECTION}") == "echo {AGT_SOCKET}")
        #expect(ctx.expand("{AGT_SELECTION} {AGT_SOCKET}") == "{AGT_SOCKET} /tmp/agt.sock")
    }

    @Test func referencesSessionScopedContextDetectsSessionTokensButNotLaunchers() {
        #expect(CommandContext.referencesSessionScopedContext("echo {AGT_SESSION_PWD}"))
        #expect(CommandContext.referencesSessionScopedContext(#"rm -rf "$AGT_SESSION_PWD"/*"#))
        #expect(CommandContext.referencesSessionScopedContext("echo ${AGT_WORKSPACE_NAME}"))
        #expect(CommandContext.referencesSessionScopedContext("printf %s {AGT_SELECTION}"))
        // launcher tokens (socket/window/pane) must not count, so a launcher stays firable.
        #expect(!CommandContext.referencesSessionScopedContext(#"agtermctl session new --command "ssh work""#))
        #expect(!CommandContext.referencesSessionScopedContext("agtermctl --socket {AGT_SOCKET} session new"))
        #expect(!CommandContext.referencesSessionScopedContext("open -a Safari {AGT_WINDOW_ID} {AGT_PANE}"))
    }
}
