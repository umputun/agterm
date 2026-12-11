import Foundation
import Testing
@testable import agtermCore

struct PasteOfferTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47])
    private static let file = URL(fileURLWithPath: "/tmp/my report.png")
    private static let web = URL(string: "https://example.com/a?b=c")!

    @Test func urlTextEscapesAFilePathAndAWebAddress() {
        #expect(PasteOffer.urlText(Self.file) == "/tmp/my\\ report.png")
        #expect(PasteOffer.urlText(Self.web) == "https://example.com/a\\?b=c")
    }
}
