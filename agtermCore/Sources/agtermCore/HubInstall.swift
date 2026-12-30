#if os(macOS)
import CryptoKit
import Foundation

/// HubInstall finds the agterm-hub program, installs a missing one and opens it, behind Help ▸ Install Hub….
/// Every call blocks, so none belongs on the main thread.
public struct HubInstall: Sendable {
    /// Failure says in the user's words what went wrong and what to do about it.
    public struct Failure: Error, Equatable {
        public let message: String
    }

    typealias Download = @Sendable (_ url: URL, _ file: URL, _ limit: Int) throws -> Void

    /// installLimit is how long Homebrew may take, in seconds.
    public static let installLimit: TimeInterval = 15 * 60
    static let openLimit: TimeInterval = 90
    static let programName = "agterm-hub"
    static let cask = "umputun/apps/agterm-hub"
    static let releases = "https://github.com/umputun/agterm-hub/releases"
    static let latestRelease = URL(string: "https://api.github.com/repos/umputun/agterm-hub/releases/latest")!

    /// signer is the Developer ID team that signs agterm. The checksum comes from the same release as the program, so it cannot
    /// tell who made the two.
    static let signer = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
        + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = H7K73622CK"

    private let environment: [String: String]
    private let folders: [String]
    private let target: URL
    private let signer: String
    private let download: Download

    /// environment is the app's own. A Dock launch has a short PATH, so the usual folders are searched as well.
    public init(home: URL, environment: [String: String]) {
        // without isDirectory these two would look at the disk, on the caller's thread
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        let path = CommandPath.widened(environment["PATH"], bundledCLIDirectory: nil)
        self.init(target: bin.appendingPathComponent(Self.programName, isDirectory: false),
                  folders: path.split(separator: ":").map(String.init) + [bin.path],
                  environment: environment.merging(["PATH": path]) { $1 }, signer: Self.signer, download: ReleaseDownload.fetch)
    }

    init(target: URL, folders: [String], environment: [String: String], signer: String, download: @escaping Download) {
        self.target = target
        self.signer = signer
        self.folders = folders
        self.environment = environment
        self.download = download
    }

    /// installed is the full path of the program, nil when this Mac has none.
    public func installed() -> String? { find(Self.programName, in: folders) }

    /// install returns the full path of the program it installed.
    public func install() throws -> String {
        // a brew in /usr/local is a leftover of an Intel Mac, and refuses to install on this processor
        if let brew = find("brew", in: folders.filter { $0 != CLIInstall.installDirectory }) { return try installCask(brew) }
        return try installRelease()
    }

    /// open runs `agterm-hub open` with `environment`, which names the window it opens in and the session it opens from.
    public func open(_ program: String, environment: [String: String]) throws {
        let ended: Ended
        do {
            ended = try run(program, ["open"], environment: environment, limit: Self.openLimit)
        } catch let failure as Failure {
            // moving away the link of a cask would leave Homebrew sure that the cask is still installed
            throw Failure(message: failure.message + "\n\n" + (program == target.path
                ? "Move that file away, then choose Help ▸ Install Hub… again to install it anew."
                : "Install it again the way it was installed. With Homebrew, run this in a terminal:\nbrew reinstall --cask \(Self.cask)"))
        }
        guard ended.status != 0 else { return }
        throw Failure(message: ended.explained("agterm-hub could not open its page")
            + "\n\nTo see what is missing, run this in a terminal:\n\(CLIInstall.shellQuote(program)) doctor")
    }

    private func find(_ name: String, in folders: [String]) -> String? {
        folders.map { $0 + "/" + name }.first { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
    }

    private func installCask(_ brew: String) throws -> String {
        let ended = try run(brew, ["install", "--cask", Self.cask], environment: environment, limit: Self.installLimit)
        guard ended.status == 0 else {
            throw Failure(message: ended.explained("Homebrew could not install agterm-hub")
                + "\n\nTo see all of it, run this in a terminal:\nbrew install --cask \(Self.cask)")
        }
        guard let program = installed() else {
            throw Failure(message: "Homebrew says that agterm-hub is installed, but the program is not there. "
                + "Run this in a terminal:\nbrew reinstall --cask \(Self.cask)")
        }
        return program
    }

    private func installRelease() throws -> String {
        let fm = FileManager.default
        try prepareTarget()
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target.deletingLastPathComponent(),
                              create: true)
        defer { try? fm.removeItem(at: work) }

        let answer = work.appendingPathComponent("latest.json")
        do {
            try download(Self.latestRelease, answer, 1 << 20)
        } catch let refused as ReleaseDownload.Refused where refused.status == 404 {
            throw Failure(message: "agterm-hub has no release to download yet. Try again later, or look at \(Self.releases).")
        } catch {
            throw Self.unreachable(error)
        }
        guard let version = Self.version(latest: try Data(contentsOf: answer)) else {
            throw Failure(message: "GitHub gave no version of agterm-hub that agterm understands. Try again later, or look at \(Self.releases).")
        }

        let asset = "agterm-hub_\(version)_darwin_arm64.tar.gz"
        let archive = work.appendingPathComponent("archive"), checksums = work.appendingPathComponent("checksums")
        do {
            try download(Self.assetURL("agterm-hub_\(version)_checksums.txt", version: version), checksums, 1 << 16)
            try download(Self.assetURL(asset, version: version), archive, ServerInstall.downloadLimit)
        } catch {
            throw Self.unreachable(error)
        }
        let digest = SHA256.hash(data: try Data(contentsOf: archive, options: .alwaysMapped)).map { String(format: "%02x", $0) }.joined()
        let expected = try? ServerInstall.checksum(for: asset, in: String(decoding: Data(contentsOf: checksums), as: UTF8.self))
        guard digest == expected else {
            throw Failure(message: "The download of agterm-hub is broken: it does not match its checksum. Nothing was installed. "
                + "Choose Help ▸ Install Hub… again to download it anew.")
        }

        // tar writes the bytes of the one member to a file of ours, so no path, link or mode of the archive reaches the disk
        let program = work.appendingPathComponent(Self.programName)
        let unpacked = try run("/usr/bin/tar", ["-xOqnzf", archive.path, "--", Self.programName], environment: environment, limit: 60,
                               output: program)
        guard unpacked.status == 0 else {
            throw Failure(message: unpacked.explained("agterm-hub could not be unpacked") + "\n\nNothing was installed. "
                + "Check that this Mac has free disk space, then choose Help ▸ Install Hub… again.")
        }
        guard let size = try fm.attributesOfItem(atPath: program.path)[.size] as? Int, size > 0 else {
            throw Failure(message: "The release \(version) of agterm-hub has no program in it. Nothing was installed. "
                + "Try again later, or look at \(Self.releases).")
        }
        guard try run("/usr/bin/codesign", ["--verify", "--strict", "-R=\(signer)", program.path], environment: environment,
                      limit: 60).status == 0 else {
            throw Failure(message: "The downloaded agterm-hub does not have the signature of its developer. Nothing was installed. "
                + "Try again later, or look at \(Self.releases).")
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try fm.moveItem(at: program, to: target)
        return target.path
    }

    private func prepareTarget() throws {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent().path
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        guard fm.isWritableFile(atPath: folder) else {
            throw Failure(message: "agterm-hub goes to the folder \(folder), and agterm cannot write there. Make that folder writable, "
                + "then choose Help ▸ Install Hub… again.")
        }
        guard (try? fm.attributesOfItem(atPath: target.path)) == nil else {
            throw Failure(message: "\(target.path) is there already and is not a program that runs. Move it away, "
                + "then choose Help ▸ Install Hub… again.")
        }
    }

    /// version reads the tag of GitHub's answer, which names a file and an address, so nothing but `vN.N.N` counts.
    static func version(latest answer: Data) -> String? {
        struct Release: Decodable { let tag_name: String }
        guard let tag = try? JSONDecoder().decode(Release.self, from: answer).tag_name,
              tag.wholeMatch(of: /v[0-9]+\.[0-9]+\.[0-9]+/) != nil else { return nil }
        return String(tag.dropFirst())
    }

    static func assetURL(_ name: String, version: String) -> URL {
        URL(string: "\(releases)/download/v\(version)/\(name)")!
    }

    private static func unreachable(_ error: Error) -> Failure {
        switch error {
        case let refused as ReleaseDownload.Refused:
            Failure(message: "agterm-hub could not be downloaded: \(refused). Try again later, or look at \(releases).")
        case is URLError:
            Failure(message: "agterm-hub could not be downloaded from GitHub. \(error.localizedDescription) "
                + "Check the network, then choose Help ▸ Install Hub… again.")
        default:
            Failure(message: "The download of agterm-hub could not be saved. \(error.localizedDescription) "
                + "Check that this Mac has free disk space, then choose Help ▸ Install Hub… again.")
        }
    }

    private struct Ended {
        /// status is nil for a program that was stopped at its limit.
        let status: Int32?
        let said: String

        func explained(_ what: String) -> String {
            guard status != nil else { return "\(what): it took too long and was stopped." }
            return said.isEmpty ? "\(what)." : "\(what). It said:\n\n\(said)"
        }
    }

    /// run waits for a program and keeps the end of what it said. That goes to a file, since a server the program leaves behind
    /// could hold a pipe open. `output` takes stdout alone.
    private func run(_ program: String, _ arguments: [String], environment: [String: String], limit: TimeInterval,
                     output: URL? = nil) throws -> Ended {
        let fm = FileManager.default
        let log = fm.temporaryDirectory.appendingPathComponent("agterm-hub-\(UUID().uuidString).log")
        defer { try? fm.removeItem(at: log) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = fm.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { @Sendable _ in ended.signal() }
        let said = try Self.create(log)
        process.standardError = said
        process.standardOutput = try output.map(Self.create) ?? said
        do {
            try process.run()
        } catch {
            throw Failure(message: "\(program) could not be started: \(error.localizedDescription)")
        }
        guard ended.wait(timeout: .now() + limit) == .success else {
            process.terminate()
            if ended.wait(timeout: .now() + 5) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            return Ended(status: nil, said: "")
        }
        return Ended(status: process.terminationStatus, said: Self.lastLines(of: log))
    }

    private static func create(_ file: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
        return try FileHandle(forWritingTo: file)
    }

    /// lastLines keeps five lines of bounded length, since an alert grows with its text.
    private static func lastLines(of log: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size - min(size, UInt64(CommandFailure.tailLimit)))
        let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        return text.split(whereSeparator: \.isNewline)
            .map { TerminalText.sanitized(TerminalText.strippingEscapes(String($0))).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.suffix(5).map { $0.count > 200 ? $0.prefix(200) + "…" : $0 }.joined(separator: "\n")
    }
}
#endif
