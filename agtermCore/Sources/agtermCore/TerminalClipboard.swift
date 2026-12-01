import Foundation

/// TerminalClipboard prints an OSC 52 clipboard write into the caller's pane through its zmx daemon, so
/// the write reaches every terminal attached to the pane, including one on another Mac.
public enum TerminalClipboard {
    /// maxEncodedBytes stays under the 8 MiB above which libghostty drops an OSC whole; the margin covers
    /// the `52;c;` prefix and the terminator.
    public static let maxEncodedBytes = 8 * 1024 * 1024 - 64

    public enum Failure: Error, Equatable {
        case emptyText
        case tooLarge(encodedBytes: Int)
        /// notLivePane means the environment names no agterm zmx daemon. A quick or overlay terminal, and a
        /// scratch outside Live sessions, has none.
        case notLivePane
        /// zmxNotFound carries where zmx was expected, nil when the CLI's own path is unknown.
        case zmxNotFound(path: String?)
        case printFailed(status: Int32, stderr: String)
    }

    static func sequence(for text: Data) throws -> Data {
        guard !text.isEmpty else { throw Failure.emptyText }
        let encoded = text.base64EncodedData()
        guard encoded.count <= maxEncodedBytes else { throw Failure.tooLarge(encodedBytes: encoded.count) }
        return Data("\u{1b}]52;c;".utf8) + encoded + Data([0x07])
    }

    /// daemon is the pane's zmx daemon name. Only a name agterm would have created is accepted, so a
    /// `ZMX_SESSION` inherited from an unrelated zmx session is never printed into. `ZMX_DIR` must be
    /// set because zmx reads it from the environment `copy` passes on.
    static func daemon(environment: [String: String]) throws -> String {
        guard let session = environment["ZMX_SESSION"], ZmxSupport.isDaemonName(session),
              let directory = environment["ZMX_DIR"], !directory.isEmpty else { throw Failure.notLivePane }
        return session
    }

    /// zmxPath is the zmx beside the CLI in `Contents/MacOS`; `clientPath` is the CLI's resolved real
    /// path. PATH is not searched: only the bundled zmx is known to match this build.
    static func zmxPath(clientPath: String?, fileManager: FileManager = .default) throws -> String {
        guard let clientPath else { throw Failure.zmxNotFound(path: nil) }
        let path = ((clientPath as NSString).deletingLastPathComponent as NSString).appendingPathComponent("zmx")
        guard fileManager.isExecutableFile(atPath: path) else { throw Failure.zmxNotFound(path: path) }
        return path
    }

    #if !os(iOS)
    /// copy returns once `zmx print` exits zero. That confirms neither that the daemon received the
    /// write nor that a terminal applied it: zmx reads no reply, and each terminal applies its own
    /// clipboard-write policy.
    public static func copy(_ text: Data, clientPath: String?, environment: [String: String],
                            zmx: String? = nil) throws {
        let sequence = try sequence(for: text)
        let daemon = try daemon(environment: environment)
        let executable = try zmx ?? zmxPath(clientPath: clientPath)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["print", daemon]
        // empty is unset to zmx; an inherited prefix would resolve a name agterm never created
        process.environment = environment.merging(["ZMX_SESSION": "", "ZMX_SESSION_PREFIX": ""]) { _, new in new }
        let stdin = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        try process.run()
        // a zmx that exits before reading everything must surface as its status, not kill this process
        #if canImport(Darwin)
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? stdin.fileHandleForWriting.write(contentsOf: sequence)
        #else
        withBrokenPipeSignalBlocked { try? stdin.fileHandleForWriting.write(contentsOf: sequence) }
        #endif
        try? stdin.fileHandleForWriting.close()
        let diagnostics = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.printFailed(status: process.terminationStatus,
                                      stderr: String(decoding: diagnostics, as: UTF8.self))
        }
    }
    #endif

    #if !canImport(Darwin)
    // linux has no per-descriptor SIGPIPE switch; a broken-pipe SIGPIPE goes to the writing thread, so blocking
    // and draining it there keeps the write's EPIPE and leaves every other thread alone
    private static func withBrokenPipeSignalBlocked(_ body: () -> Void) {
        var pipeSignal = sigset_t()
        sigemptyset(&pipeSignal)
        sigaddset(&pipeSignal, SIGPIPE)
        var previous = sigset_t()
        pthread_sigmask(SIG_BLOCK, &pipeSignal, &previous)
        body()
        var pending = sigset_t()
        sigpending(&pending)
        if sigismember(&pending, SIGPIPE) == 1 {
            var noWait = timespec()
            _ = sigtimedwait(&pipeSignal, nil, &noWait)
        }
        pthread_sigmask(SIG_SETMASK, &previous, nil)
    }
    #endif
}
