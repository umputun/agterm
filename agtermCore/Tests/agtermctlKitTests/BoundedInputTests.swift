import Foundation
import Testing
@testable import agtermctlKit

struct BoundedInputTests {
    private func pipeWith(_ text: String, closed: Bool = true) -> (read: Int32, write: Int32) {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        _ = text.withCString { write(ends[1], $0, strlen($0)) }
        if closed { close(ends[1]) }
        return (ends[0], closed ? -1 : ends[1])
    }

    @Test func aWriterThatNeverClosesIsNothingByTheDeadline() {
        let ends = pipeWith("partial", closed: false)
        defer {
            close(ends.read)
            close(ends.write)
        }
        #expect(BoundedInput.read(from: ends.read, limit: 32, until: Date().addingTimeInterval(0.2)) == nil)
    }
}
