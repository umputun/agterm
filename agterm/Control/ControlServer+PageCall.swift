import agtermCore
import Darwin
import Foundation
import os

extension ControlServer {
    nonisolated static let maxPageCallReplyBytes = 1 << 20

    /// adoptPageCall starts a valid `session.overlay.call` and takes `descriptor` over, returning nil at once. A refusal
    /// leaves the descriptor with the accept loop, which writes it.
    func adoptPageCall(_ request: ControlRequest, descriptor: Int32) -> ControlResponse? {
        guard boundSocketPath != nil else { return Self.pageCallsStopped }
        guard pageCalls.count < pageCallLimit else {
            return ControlResponse(ok: false, error: "\(pageCallLimit) page calls are already waiting", code: .busy)
        }
        guard let connection = PageCallConnection(descriptor: descriptor, writer: responseWriter) else {
            return ControlResponse(ok: false, error: "no resources to wait for the page", code: .busy)
        }
        let id = ObjectIdentifier(connection)
        // straight to the dispatcher: a call is never routed to another host and changes no window
        let task = Task {
            let response = await ControlDispatcher(actions: self).dispatch(request)
            connection.finish(response ?? ControlResponse(ok: false, error: "the call was not handled", code: .failed))
        }
        pageCalls[id] = PendingPageCall(connection: connection, task: task)
        connection.activate(onLost: { task.cancel() }, onClosed: { [weak self] in
            Task { @MainActor in self?.pageCalls[id] = nil }
        })
        return nil
    }

    func callPage(_ call: PageCall) async -> PageCallOutcome {
        guard let calls = HtmlOverlayRegistry.shared.existingWeb(call.pageID)?.calls else {
            return .failure(.noService, "no page with that id takes calls")
        }
        return await calls.call(call, deadline: pageCallDeadline)
    }

    func shutdownPageCalls() {
        for call in pageCalls.values {
            call.connection.finish(Self.pageCallsStopped)
            call.task.cancel()
        }
    }

    private static let pageCallsStopped = ControlResponse(ok: false, error: "agterm stopped serving control requests", code: .gone)
}

/// PendingPageCall holds its place in `ControlServer.pageCalls` until its socket is closed, so a caller slow to read
/// its reply still counts.
struct PendingPageCall {
    let connection: PageCallConnection
    let task: Task<Void, Never>
}

/// PageCallConnection owns the socket of one page call: it watches for the caller hanging up, then writes at most one
/// reply and closes. The socket is closed only after the watch has ended, so a reused descriptor is never watched.
final class PageCallConnection: Sendable {
    private struct State {
        var finished = false
        var response: ControlResponse?
    }

    private let descriptor: Int32
    private let watch: Int32
    private let source: any DispatchSourceRead
    private let writer: ControlServer.ResponseWriter
    private let state = OSAllocatedUnfairLock(initialState: State())

    init?(descriptor: Int32, writer: @escaping ControlServer.ResponseWriter) {
        // a read source would take a caller that only half-closed, as `nc` does, for one that is gone. The write filter
        // reports EOF only for a full close, and EV_CLEAR keeps a writable socket from waking it over and over.
        let watch = kqueue()
        guard watch >= 0 else { return nil }
        var change = kevent(ident: UInt(descriptor), filter: Int16(EVFILT_WRITE), flags: UInt16(EV_ADD | EV_CLEAR),
                            fflags: 0, data: 0, udata: nil)
        guard kevent(watch, &change, 1, nil, 0, nil) == 0 else {
            close(watch)
            return nil
        }
        // a shell spawned during the wait must not keep the caller's socket open
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        self.descriptor = descriptor
        self.watch = watch
        self.writer = writer
        source = DispatchSource.makeReadSource(fileDescriptor: watch, queue: .global(qos: .userInitiated))
    }

    /// activate must be called once, or the socket is never closed.
    func activate(onLost: @escaping @Sendable () -> Void, onClosed: @escaping @Sendable () -> Void) {
        source.setEventHandler { [self] in
            var event = kevent()
            var now = timespec()
            guard kevent(watch, nil, 0, &event, 1, &now) == 1, Int32(event.flags) & EV_EOF != 0 else { return }
            finish(nil)
            onLost()
        }
        // capturing self here keeps the connection alive until it is closed
        source.setCancelHandler { [self] in
            close(watch)
            // type the worker separately because swift 6.2 can import the thread block as @MainActor
            let work: @Sendable () -> Void = { [self] in
                if let response = state.withLock({ $0.response }) { _ = writer(descriptor, Self.bounded(response)) }
                close(descriptor)
                onClosed()
            }
            let worker = Thread(block: work)
            worker.name = "com.umputun.agterm.control.page-call"
            worker.start()
        }
        source.activate()
    }

    /// finish ends the call with its first caller's `response`, nil when nobody is left to read one.
    func finish(_ response: ControlResponse?) {
        let first = state.withLock { state in
            guard !state.finished else { return false }
            state = State(finished: true, response: response)
            return true
        }
        if first { source.cancel() }
    }

    // the page bounds the handler's value; the envelope and its escaping can still pass the limit
    private static func bounded(_ response: ControlResponse) -> ControlResponse {
        let limit = ControlServer.maxPageCallReplyBytes
        guard let line = try? JSONEncoder().encode(response), line.count >= limit else { return response }
        return ControlResponse(ok: false, error: "the reply is larger than \(limit) bytes", code: .tooLarge)
    }
}
