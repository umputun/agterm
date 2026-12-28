import Foundation
import agtermCore

enum ControlSocketTestClient {
    // a blocking socket read parks its thread, so it runs on its own thread, never the shared pool
    static func offThread(_ body: @escaping @Sendable () -> ControlResponse?) -> Task<ControlResponse?, Never> {
        Task {
            await withCheckedContinuation { continuation in
                Thread { continuation.resume(returning: body()) }.start()
            }
        }
    }

    static func roundTrip(_ request: ControlRequest, at path: String) -> ControlResponse? {
        guard let fd = send(request, at: path) else { return nil }
        defer { close(fd) }
        return reply(on: fd)
    }

    /// send returns the connection with `request` written and its reply unread; the caller closes it.
    static func send(_ request: ControlRequest, at path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var sent = false
        defer { if !sent { close(fd) } }
        var wait = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { _ = strlcpy($0, path, capacity) }
        }
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        guard connected, var payload = try? JSONEncoder().encode(request) else { return nil }
        payload.append(UInt8(ascii: "\n"))
        guard payload.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, $0.count) }) == payload.count else { return nil }
        sent = true
        return fd
    }

    static func reply(on fd: Int32) -> ControlResponse? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !data.contains(UInt8(ascii: "\n")) {
            let n = read(fd, &buffer, buffer.count)
            guard n > 0 else { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return try? JSONDecoder().decode(ControlResponse.self, from: data.prefix { $0 != UInt8(ascii: "\n") })
    }
}
