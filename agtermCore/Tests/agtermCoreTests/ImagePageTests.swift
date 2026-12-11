import Foundation
import Testing
@testable import agtermCore

struct ImagePageTests {
    @Test(arguments: [
        ([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0], "image/png"),
        ([0xFF, 0xD8, 0xFF, 0xE0, 0], "image/jpeg"),
        (Array("GIF89a..".utf8), "image/gif"),
        (Array("GIF87a..".utf8), "image/gif"),
        (Array("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8), "image/webp"),
        (Array("<svg xmlns=".utf8), nil),
        (Array("<html><body>".utf8), nil),
        (Array("RIFF\u{0}\u{0}\u{0}\u{0}WAVEfmt ".utf8), nil),
        ([0x89, 0x50, 0x4E], nil),
        ([], nil),
    ] as [([UInt8], String?)])
    func signatureNamesOnlyTheFourRasterFormats(_ bytes: [UInt8], _ expected: String?) {
        #expect(ImagePage.mimeType(sniffing: Data(bytes)) == expected)
    }

    @Test(arguments: [(10_000, 10_000, true), (10_000, 10_001, false), (12_000, 12_000, false), (Int.max, 2, false)])
    func pixelLimitRefusesADecompressionBombsPromisedSize(_ width: Int, _ height: Int, _ allowed: Bool) {
        #expect(ImagePage.allowsPixels(width: width, height: height) == allowed)
    }

    @Test func htmlEscapesTheSourceItIsGiven() {
        let html = ImagePage.html(src: "agterm-page://p/image/1?a=\"b\"&c")
        #expect(html.contains("src=\"agterm-page://p/image/1?a=&quot;b&quot;&amp;c\""))
        #expect(html.contains("width:100%;height:100%;object-fit:contain"))
    }
}
