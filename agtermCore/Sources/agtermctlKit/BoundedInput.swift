import Foundation

/// BoundedInput reads input another process writes and closes, within a size and a time limit.
enum BoundedInput {
    /// read returns what `fd` holds up to its end; nil past `limit` bytes, once `deadline` passes, or on a read error,
    /// so a stalled or runaway writer never holds the caller.
    static func read(from fd: Int32, limit: Int, until deadline: Date) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let count = poll(&ready, 1, Int32(min(left, 1) * 1000))
            if count < 0, errno != EINTR { return nil }
            guard count > 0 else { continue }
            let got = Foundation.read(fd, &buffer, buffer.count)
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { return nil }
            if got == 0 { return data }
            data.append(buffer, count: got)
            guard data.count <= limit else { return nil }
        }
    }
}
