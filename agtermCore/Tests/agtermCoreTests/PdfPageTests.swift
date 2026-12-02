import Foundation
import Testing
@testable import agtermCore

struct PdfPageTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    @Test(arguments: ["%PDF-", "%PDF-1.7\n%\u{E2}\u{E3}\n1 0 obj", "%PDF-2.0"])
    func aSignatureAtTheStartIsAPdf(_ text: String) {
        #expect(PdfPage.isPdf(Data(text.utf8)))
    }

    @Test(arguments: [
        Data(), Data("%PDF".utf8), Data("%pdf-1.7".utf8), Data(" %PDF-1.7".utf8), Data("<html>%PDF-1.7".utf8),
        Data([0xEF, 0xBB, 0xBF] + Array("%PDF-1.7".utf8)),
    ])
    func anythingElseIsNot(_ data: Data) {
        #expect(!PdfPage.isPdf(data))
    }

    @Test func aReadablePdfUnderTheCapPassesTheCheck() throws {
        let file = dir.appendingPathComponent("spec.pdf")
        try Data("%PDF-1.7\n".utf8).write(to: file)
        #expect(throws: Never.self) { try PdfPage.check(path: file.path).get() }
    }

    @Test func aFileWithoutTheSignatureIsNotAPdf() throws {
        let file = dir.appendingPathComponent("fake.pdf")
        try Data("<html><script>x</script>".utf8).write(to: file)
        #expect(throws: PdfPage.Failure.notPdf(file.path)) { try PdfPage.check(path: file.path).get() }
        #expect("\(PdfPage.Failure.notPdf(file.path))" == "not a pdf file: \(file.path)")
    }

    @Test(arguments: ["", "%PDF"])
    func aFileShorterThanTheSignatureIsNotAPdf(_ text: String) throws {
        let file = dir.appendingPathComponent("short-\(text.count).pdf")
        try Data(text.utf8).write(to: file)
        #expect(throws: PdfPage.Failure.notPdf(file.path)) { try PdfPage.check(path: file.path).get() }
    }

    @Test func aFileOverTheCapIsTooLarge() throws {
        let file = dir.appendingPathComponent("big.pdf")
        try Data("%PDF-1.7\n".utf8).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(PdfPage.maxBytes + 1))
        try handle.close()
        #expect(throws: PdfPage.Failure.tooLarge(file.path)) { try PdfPage.check(path: file.path).get() }
    }

    @Test func readReturnsTheWholeCheckedFile() throws {
        let file = dir.appendingPathComponent("doc.pdf")
        let bytes = Data("%PDF-1.4\n1 0 obj<<>>endobj\n%%EOF\n".utf8)
        try bytes.write(to: file)
        #expect(try PdfPage.read(path: file.path).get() == bytes)
    }

    @Test func readRefusesWhatCheckRefuses() throws {
        let fake = dir.appendingPathComponent("fake.pdf")
        try Data("<html>".utf8).write(to: fake)
        let missing = dir.appendingPathComponent("gone.pdf").path
        #expect(throws: PdfPage.Failure.notPdf(fake.path)) { try PdfPage.read(path: fake.path).get() }
        #expect(throws: PdfPage.Failure.unreadable(missing)) { try PdfPage.read(path: missing).get() }
    }

    @Test func aMissingFileOrADirectoryIsUnreadable() {
        let missing = dir.appendingPathComponent("gone.pdf").path
        #expect(throws: PdfPage.Failure.unreadable(missing)) { try PdfPage.check(path: missing).get() }
        #expect(throws: PdfPage.Failure.unreadable(dir.path)) { try PdfPage.check(path: dir.path).get() }
    }
}
