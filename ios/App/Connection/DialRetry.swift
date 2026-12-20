import agtermCore
import Foundation
import NIOCore
import NIOPosix

/// DialFailure is why a dial never reached the host, for the words the user sees; nil for every other error.
enum DialFailure: Equatable {
    /// unreachable is no route to the host: off its network, or iOS's Local Network access not granted.
    case unreachable
    case refused
    case timedOut

    init?(_ error: Error) {
        if case ChannelError.connectTimeout = error {
            self = .timedOut
            return
        }
        if error as? LinkError == .timedOut("connect") {
            self = .timedOut
            return
        }
        // ClientBootstrap wraps each address's socket error in NIOConnectionError; a name that never resolved has none
        let codes = (error as? NIOConnectionError).map { $0.connectionErrors.compactMap { ($0.error as? IOError)?.errnoCode } }
            ?? [(error as? IOError)?.errnoCode].compactMap { $0 }
        guard let failure = DialFailure(codes: codes) else { return nil }
        self = failure
    }

    /// init(codes:) names a dial by its addresses' errors: a refusal or a timeout on one address outranks no route on
    /// another, so only a dial that found no route anywhere reads as unreachable.
    init?(codes: [Int32]) {
        if codes.contains(ECONNREFUSED) {
            self = .refused
            return
        }
        if codes.contains(ETIMEDOUT) {
            self = .timedOut
            return
        }
        guard !codes.isEmpty, codes.allSatisfy({ $0 == EHOSTUNREACH || $0 == ENETUNREACH }) else { return nil }
        self = .unreachable
    }

    var words: String {
        switch self {
        case .unreachable: "no route to host"
        case .refused: "connection refused"
        case .timedOut: "timed out"
        }
    }
}

/// DialRetry dials again while the dial is `unreachable`. iOS answers that way while the user has not yet answered its
/// Local Network prompt (TN3179), so one budget covers every dial and pause until the user has had time to allow it.
@MainActor
struct DialRetry {
    var budget: TimeInterval = 30
    var pause: TimeInterval = 1
    let sleep: RemoteCatalogClient.Sleep
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// run gives `dial` the time left, capped at `limit`, and calls `waiting` before each pause.
    func run<T>(limit: TimeInterval, waiting: () -> Void, dial: (TimeInterval) async throws -> T) async throws -> T {
        let end = now() + budget
        while true {
            do {
                return try await dial(min(limit, max(end - now(), 0)))
            } catch where DialFailure(error) == .unreachable && end - now() > pause {
                waiting()
                await sleep(pause)
                try Task.checkCancellation()
            }
        }
    }
}
