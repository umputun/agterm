#if os(macOS)
import Foundation

/// ReleaseDownload fetches one release asset into a private file, stopping at the size limit while it writes
/// and refusing a non-2xx answer or a redirect off HTTPS. `fetch` blocks its thread until the file is complete.
public final class ReleaseDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public struct Refused: Error, CustomStringConvertible {
        public let description: String
        /// status is the HTTP status of an answer other than 2xx, nil for every other refusal.
        public var status: Int?
    }

    private let handle: FileHandle
    private let limit: Int
    private let done = DispatchSemaphore(value: 0)
    // written on the session's delegate queue, read after `done` is signaled
    private var written = 0
    private(set) var failure: Error?

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = limit
    }

    public static func fetch(_ url: URL, to file: URL, limit: Int) throws {
        guard url.scheme == "https" else { throw Refused(description: "not an https URL") }
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Refused(description: "could not create \(file.path)")
        }
        let download = ReleaseDownload(handle: try FileHandle(forWritingTo: file), limit: limit)
        defer { try? download.handle.close() }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .ephemeral, delegate: download, delegateQueue: queue)
        session.dataTask(with: url).resume()
        download.done.wait()
        session.finishTasksAndInvalidate()
        if let failure = download.failure { throw failure }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard request.url?.scheme == "https" else {
            failure = Refused(description: "redirected off https to \(request.url?.absoluteString ?? "nothing")")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode
            failure = Refused(description: "the server answered \(status ?? 0)", status: status)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        written += data.count
        guard written <= limit else {
            failure = Refused(description: "larger than \(limit) bytes")
            dataTask.cancel()
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if failure == nil, let error { failure = error }
        done.signal()
    }
}
#endif
