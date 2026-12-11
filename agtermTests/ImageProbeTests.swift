import AppKit
import XCTest
@testable import agterm
import agtermCore

final class ImageProbeTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-image-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testAFifoIsRefusedWithoutBlocking() {
        let fifo = dir.appendingPathComponent("pipe.png").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)

        XCTAssertEqual(failure(fifo), ImageFile.Failure.unreadable(fifo).description)
    }

    private func failure(_ path: String) -> String? {
        guard case .failure(let failure) = ImageProbe.load(path: path) else { return nil }
        return failure.description
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}
