import Foundation
import Testing
@testable import agterm

@MainActor
struct QuestionExcerptTests {
    @Test func inlineMarkdownRendersAndLineBreaksStay() {
        let rendered = QuestionExcerpt.rendered("Two ways:\n- **rebuild** the `zmx` pin\n- skip Linux")

        #expect(String(rendered.characters) == "Two ways:\n- rebuild the zmx pin\n- skip Linux")
        #expect(rendered.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        #expect(rendered.runs.contains { $0.inlinePresentationIntent == .code })
    }

    @Test func aLinkKeepsItsLabelAndLosesItsTarget() {
        let rendered = QuestionExcerpt.rendered("see [the docs](mailto:a@b.c) and <https://example.com>")

        #expect(String(rendered.characters) == "see the docs and https://example.com")
        #expect(rendered.runs.allSatisfy { $0.link == nil })
    }
}
