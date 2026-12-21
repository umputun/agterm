import Foundation

/// TextLineIndex maps a text page's lines to UTF-16 offsets in its shown text, whose line breaks are all LF. It holds
/// each line's start, the empty line after a final LF included, then the text's length, so line `n` spans
/// `starts[n]..<starts[n + 1]`.
public struct TextLineIndex: Equatable, Sendable {
    public private(set) var starts: [Int]

    public init(_ text: NSString) {
        starts = [0]
        Self.appendBreaks(of: text, from: 0, to: &starts)
        starts.append(text.length)
    }

    /// lineCount is the number of lines a reader sees, the empty line after a final LF left out, as `text.js` counts.
    public var lineCount: Int {
        let count = starts.count - 1
        return count > 1 && starts[count - 1] == starts[count] ? count - 1 : count
    }

    /// line is the 0-based line holding UTF-16 offset `offset`.
    public func line(at offset: Int) -> Int {
        var low = 0, high = starts.count - 2
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return max(0, low)
    }

    /// apply follows one edit of the shown text: its first `cut` units removed and new text added at the end. `text`
    /// is the text after the edit and `tail` the offset in it where the new text starts. A cut inside a line leaves the rest of that line as the first line.
    public mutating func apply(cut: Int, appendedFrom tail: Int, in text: NSString) {
        var next = [0]
        next.reserveCapacity(starts.count)
        for start in starts.dropLast() where start > cut {
            next.append(start - cut)
        }
        Self.appendBreaks(of: text, from: tail, to: &next)
        next.append(text.length)
        starts = next
    }

    private static func appendBreaks(of text: NSString, from offset: Int, to starts: inout [Int]) {
        let length = text.length - offset
        guard length > 0 else { return }
        var buffer = [unichar](repeating: 0, count: length)
        text.getCharacters(&buffer, range: NSRange(location: offset, length: length))
        for index in 0..<length where buffer[index] == 0x0A { starts.append(offset + index + 1) }
    }
}
