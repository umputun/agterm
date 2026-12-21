import Foundation
import Testing
@testable import agtermCore

struct LogTailTests {
    private func stamp(inode: UInt64 = 1, size: Int) -> BoundedFile.FileStamp {
        BoundedFile.FileStamp(device: 1, inode: inode, size: size, modifiedSeconds: size, modifiedNanoseconds: 0)
    }

    @Test(arguments: [
        ("a\nb\n", "a\nb\nc\n", 0, 2, LogTail.Edit.append(droppedLines: 0, appended: "c\n")),
        ("a\r\nb\rc\n", "c\nd", 5, 1, .append(droppedLines: 2, appended: "d")),
        ("a\nb", "a\nbc\n", 0, 2, .append(droppedLines: 0, appended: "c\n")),
        ("a\nbc\n", "c\nd\n", 3, 3, .rebuild),
        ("a\nb\n", "a\nX\n", 0, 0, .rebuild),
        ("a\nb\n", "x\ny\nz\n", 0, 2, .rebuild),
        ("a\nb\r", "a\nb\r\nc", 0, 3, .rebuild),
        ("a\nb\n", "a\nb\nc\n", 0, -1, .rebuild),
    ])
    func aNewerReadIsAppendedOnlyWhenTheKeptBytesMatch(old: String, new: String, newStart: Int, growth: Int, edit: LogTail.Edit) {
        let before = LogTail.Snapshot(text: old, lines: 0, clipped: false)
        let after = LogTail.Snapshot(text: new, lines: 0, clipped: false, startOffset: newStart)
        let size = 100

        let result = LogTail.edit(from: before, stamp: stamp(size: size), to: after,
                                  stamp: stamp(inode: growth < 0 ? 2 : 1, size: size + max(growth, 0)))

        #expect(result == edit)
    }

    // a tail ending in CR that the new read drops whole once read past the end of the shown bytes
    @Test func aRewriteDroppingEverythingShownIsRebuilt() throws {
        let before = try #require(LogTail.snapshot(Data("abc\r".utf8), offset: 0, maxLines: 1))
        let after = try #require(LogTail.snapshot(Data("hdr\nx".utf8), offset: 0, maxLines: 1))

        #expect(after.startOffset == 4)
        #expect(LogTail.edit(from: before, stamp: stamp(size: 4), to: after, stamp: stamp(size: 5)) == .rebuild)
    }
}
