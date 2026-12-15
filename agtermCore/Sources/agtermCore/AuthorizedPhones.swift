import Foundation

/// PhoneKey is the public key an iPhone sends `phone redeem`: a P-256 ECDSA key and nothing else.
public struct PhoneKey: Equatable, Sendable {
    public static let type = "ecdsa-sha2-nistp256"

    /// blob is the decoded key: its type, curve and 65-byte uncompressed point.
    public let blob: Data

    /// Refusal is why a key is not installed.
    public enum Refusal: Error, Equatable {
        case notOneLine
        case notOneKey
        case unsupportedType(String)
        case malformed

        public var message: String {
            switch self {
            case .notOneLine: "the key must be one line"
            case .notOneKey: "the key must be ecdsa-sha2-nistp256, the key, and at most a comment"
            case .unsupportedType(let type): "\(type) keys are not installed; an agterm phone key is ecdsa-sha2-nistp256"
            case .malformed: "the key is not a valid ecdsa-sha2-nistp256 public key"
            }
        }
    }

    /// parse reads `ecdsa-sha2-nistp256 BASE64 [comment]` from one line; options, other key types and extra fields
    /// are refused.
    public static func parse(_ text: String) throws -> PhoneKey {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\t" }) else {
            throw Refusal.notOneLine
        }
        let fields = line.unicodeScalars.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { String(Substring($0)) }
        guard fields.count == 2 || fields.count == 3 else { throw Refusal.notOneKey }
        guard fields[0] == type else { throw Refusal.unsupportedType(fields[0]) }
        guard let blob = Data(base64Encoded: fields[1]), isValidBlob(blob) else { throw Refusal.malformed }
        return PhoneKey(blob: blob)
    }

    init(blob: Data) { self.blob = blob }

    /// base64 is the blob re-encoded, so nothing of the pasted text reaches the file but its decoded bytes.
    public var base64: String { blob.base64EncodedString() }

    static func isValidBlob(_ blob: Data) -> Bool {
        var reader = SSHWireReader(blob)
        guard reader.string() == Data(type.utf8), reader.string() == Data("nistp256".utf8),
              let point = reader.string(), point.count == 65, point.first == 0x04 else { return false }
        return reader.atEnd
    }
}

/// SSHWireReader reads the length-prefixed strings of an ssh key blob.
struct SSHWireReader {
    private let data: Data
    private var offset: Int

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    var atEnd: Bool { offset == data.endIndex }

    mutating func string() -> Data? {
        guard data.endIndex - offset >= 4 else { return nil }
        let length = data[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
        guard data.endIndex - offset - 4 >= length else { return nil }
        defer { offset += 4 + length }
        return data[offset + 4..<offset + 4 + length]
    }

    mutating func uint32() -> UInt32? {
        guard data.endIndex - offset >= 4 else { return nil }
        defer { offset += 4 }
        return data[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// AuthorizedPhone is one phone whose key agterm installed.
public struct AuthorizedPhone: Equatable, Sendable, Identifiable {
    public let id: UUID
    /// paired is the local calendar day the key was added, as `yyyy-mm-dd`.
    public let paired: String
    public let name: String
}

/// PendingPhone is a phone's request to pair through a code that needs the host's confirmation: a row sshd ignores until
/// `confirm` turns it into the phone's entry. `digits` are drawn on the host and shown on both sides.
public struct PendingPhone: Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let digits: String
    public let expires: Date
}

/// AuthorizedPhones adds, lists and removes the phone keys agterm installs in one `authorized_keys` file, and the
/// pairing invite rows that install them (`addInvite`). A phone line is
/// `<options> ecdsa-sha2-nistp256 <key> agterm-phone:<uuid>:<yyyy-mm-dd>:<name>`, `options` or the older
/// `legacyOptions`; every line agterm did not write is kept byte for byte. The file path is always the caller's,
/// so a test never reaches the user's own.
public struct AuthorizedPhones: Sendable {
    static let marker = "agterm-phone"
    // a forward reaches only the host's loopback, which a phone page needs; a TCP reverse listener binds there too
    // unless sshd's GatewayPorts yes widens it, and permitlisten does not limit a Unix-socket one, both no more than
    // the key's shell could bind anyway
    static let options = "restrict,pty,port-forwarding,"
        + "permitopen=\"localhost:*\",permitopen=\"127.0.0.1:*\",permitopen=\"[::1]:*\","
        + "permitlisten=\"localhost:*\",permitlisten=\"127.0.0.1:*\",permitlisten=\"[::1]:*\""
    static let legacyOptions = "restrict,pty"

    /// Failure is why a change was not made. A refused redeem may still have swept expired invites and removed the
    /// invite it named, and a refused confirm removes its request.
    public enum Failure: Error, Equatable {
        /// the key is in the file on a line agterm did not write
        case keyAddedElsewhere
        case emptyName
        /// the file is a symlink whose target does not exist
        case danglingLink(String)
        /// the file resolves to one this user does not own
        case notOwned(String)
        case io(String)
        case noInvite
        case inviteExpired
        /// the request was declined, expired or withdrawn before this confirm
        case confirmationEnded
        case confirmationExpired

        public var message: String {
            switch self {
            case .keyAddedElsewhere: "this key is already in authorized_keys on a line agterm did not write, so it was not added again"
            case .emptyName: "the phone needs a name"
            case .danglingLink(let path): "\(path) is a symlink to a file that does not exist; nothing was changed"
            case .notOwned(let path): "\(path) belongs to another user; nothing was changed"
            case .io(let text): text
            case .noInvite: "this pairing code was already used or cancelled; show a new one"
            case .inviteExpired: "this pairing code expired; show a new one"
            case .confirmationEnded: "the phone's request is no longer waiting; show a new code"
            case .confirmationExpired: "the phone's request expired before it was confirmed; show a new code"
            }
        }
    }

    public enum Addition: Equatable, Sendable {
        case added(AuthorizedPhone)
        case alreadyAdded(AuthorizedPhone)
        case awaitingConfirmation(PendingPhone)
    }

    /// Removal is the entry removed, and whether the same key stays in the file on a line agterm did not write.
    public struct Removal: Equatable, Sendable {
        public let phone: AuthorizedPhone
        public let keyRemainsElsewhere: Bool
    }

    public let file: URL

    public init(file: URL) { self.file = file }

    /// list returns the phones agterm installed, in file order; none when the file does not exist. It takes no lock and
    /// creates nothing: every write replaces the file by rename, so a read sees one whole version.
    public func list() throws -> [AuthorizedPhone] {
        guard let target = try resolve(creating: false) else { return [] }
        return AuthorizedKeysLines(try read(target)?.bytes ?? Data()).phones
    }

    /// anyPaired is whether `file` holds a phone agterm installed; an unreadable file holds none. An agent question is
    /// held only for a phone, so every hold check asks this first.
    public static func anyPaired(file: URL) -> Bool {
        !((try? AuthorizedPhones(file: file).list()) ?? []).isEmpty
    }

    /// keys maps each phone agterm installed to its key, read the same way as `list`.
    public func keys() throws -> [UUID: PhoneKey] {
        guard let target = try resolve(creating: false) else { return [:] }
        let entries: [AuthorizedKeysLines.Entry] = AuthorizedKeysLines(try read(target)?.bytes ?? Data()).entries
        return Dictionary(entries.compactMap { entry in entry.phone.map { ($0.id, PhoneKey(blob: entry.blob)) } },
                          uniquingKeysWith: { first, _ in first })
    }

    /// remove deletes the entry agterm installed for phone `id`; nil when there is none.
    public func remove(_ id: UUID) throws -> Removal? {
        guard let target = try resolve(creating: false) else { return nil }
        return try locked(target) {
            guard let current = try read(target) else { return nil }
            var lines = AuthorizedKeysLines(current.bytes)
            guard let (phone, blob) = lines.removePhone(id) else { return nil }
            try write(lines.bytes, to: target, mode: current.mode)
            return Removal(phone: phone, keyRemainsElsewhere: !lines.entries(with: blob).isEmpty)
        }
    }

    /// Upgrade is whether an upgrade rewrote the phone's line or found it already current.
    public enum Upgrade: String, Sendable {
        case changed
        case current
    }

    /// upgrade gives every line agterm installed for `key` the current options, keeping every other byte; nil when no
    /// such line exists. sshd reads options at authentication, so only a new login gets them.
    public func upgrade(_ key: PhoneKey) throws -> Upgrade? {
        guard let target = try resolve(creating: false) else { return nil }
        return try locked(target) {
            guard let current = try read(target) else { return nil }
            var lines = AuthorizedKeysLines(current.bytes)
            guard let changed = lines.upgradePhones(key.blob) else { return nil }
            guard changed else { return .current }
            try write(lines.bytes, to: target, mode: current.mode)
            return .changed
        }
    }

    /// addInvite installs `invite`'s throwaway key, accepted by sshd only until it expires and only to run
    /// `redeemer phone redeem <id>`, after sweeping expired invites and requests. `redeemer` is an absolute agtermctl
    /// path. With `confirm` a redeem only records the phone's request, which `confirm` must accept.
    func addInvite(_ invite: PairingInvite, redeemer: String, confirm: Bool = false, now: Date = Date()) throws {
        guard redeemer.hasPrefix("/"), !redeemer.contains(where: { "'\"\\\n".contains($0) }) else {
            throw Failure.io("cannot use \(redeemer) in an authorized_keys command")
        }
        guard let target = try resolve(creating: true) else { throw Failure.io("cannot create \(file.path)") }
        try locked(target) {
            let current = try read(target)
            var lines = AuthorizedKeysLines(current?.bytes ?? Data())
            lines.removeInvites { $0.expires <= now }
            lines.removePendings { $0.phone.expires <= now }
            let options = "\(Self.inviteOptions(redeemer: redeemer, id: invite.id)),expiry-time=\"\(Self.expiryText(invite.expires))\""
            let marker = "\(Self.inviteMarker):\(invite.id.uuidString.lowercased()):\(Int(invite.expires.timeIntervalSince1970))"
                + (confirm ? ":\(Self.confirmFlag)" : "")
            lines.append(Data("\(options) ssh-ed25519 \(invite.publicKey) \(marker)".utf8))
            try write(lines.bytes, to: target, mode: current?.mode ?? 0o600)
        }
    }

    /// removeInvite deletes invite `id`'s row; false when it was already gone.
    @discardableResult
    public func removeInvite(_ id: UUID) throws -> Bool {
        guard let target = try resolve(creating: false) else { return false }
        return try locked(target) {
            guard let current = try read(target) else { return false }
            var lines = AuthorizedKeysLines(current.bytes)
            guard lines.removeInvites(where: { $0.id == id }) > 0 else { return false }
            try write(lines.bytes, to: target, mode: current.mode)
            return true
        }
    }

    /// InviteState is what became of an invite: still waiting, a phone's request awaiting confirmation, redeemed into the
    /// phone entry that took its id, or gone, which covers a cancel, a decline, an expiry sweep and a phone that was
    /// already added.
    public enum InviteState: Equatable, Sendable {
        case pending
        case confirming(PendingPhone)
        case added(AuthorizedPhone)
        case gone
    }

    /// inviteState reads invite `id`'s state from one read of the file.
    public func inviteState(_ id: UUID) throws -> InviteState {
        guard let target = try resolve(creating: false), let current = try read(target) else { return .gone }
        let lines = AuthorizedKeysLines(current.bytes)
        if lines.invites.contains(where: { $0.id == id }) { return .pending }
        if let pending = lines.pendings.first(where: { $0.phone.id == id }) { return .confirming(pending.phone) }
        if let phone = lines.phones.first(where: { $0.id == id }) { return .added(phone) }
        return .gone
    }

    /// redeem replaces invite `id`'s row with the phone entry for `key` in one write, the entry taking the invite's id; an
    /// invite that needs confirmation gets a request row instead, with fresh `digits` and `confirmWindow` to accept it.
    /// A key agterm already installed keeps its entry and only the row goes; a key on a line agterm did not write is
    /// refused and the row goes too. A missing or expired invite adds no phone, and every redeem sweeps expired invites
    /// and requests, its own included.
    /// `now` is read once the file lock is held, so a redeem queued behind another write cannot land after the deadline.
    public func redeem(_ id: UUID, key: PhoneKey, name: String, now: () -> Date = Date.init,
                       digits: () -> String = Self.randomDigits) throws -> Addition {
        let name = Self.cleanName(name)
        guard !name.isEmpty else { throw Failure.emptyName }
        guard let target = try resolve(creating: false) else { throw Failure.noInvite }
        return try locked(target) {
            guard let current = try read(target) else { throw Failure.noInvite }
            var lines = AuthorizedKeysLines(current.bytes)
            let now = now()
            let expired = lines.removeInvites { $0.expires <= now && $0.id != id } + lines.removePendings { $0.phone.expires <= now }
            guard let invite = lines.invites.first(where: { $0.id == id }) else {
                if expired > 0 { try write(lines.bytes, to: target, mode: current.mode) }
                throw Failure.noInvite
            }
            guard invite.expires > now else {
                lines.removeInvites { $0.id == id }
                try write(lines.bytes, to: target, mode: current.mode)
                throw Failure.inviteExpired
            }
            let matches = lines.entries(with: key.blob)
            if matches.contains(where: { $0.phone == nil }) {
                lines.removeInvites { $0.id == id }
                try write(lines.bytes, to: target, mode: current.mode)
                throw Failure.keyAddedElsewhere
            }
            if let phone = matches.first?.phone {
                lines.removeInvites { $0.id == id }
                try write(lines.bytes, to: target, mode: current.mode)
                return .alreadyAdded(phone)
            }
            if invite.confirm {
                let pending = PendingPhone(id: id, name: name, digits: digits(), expires: now.addingTimeInterval(Self.confirmWindow))
                lines.replace(invite.index, with: Self.requestLine(pending, blob: key.blob))
                try write(lines.bytes, to: target, mode: current.mode)
                return .awaitingConfirmation(pending)
            }
            let phone = AuthorizedPhone(id: id, paired: Self.day(now), name: name)
            lines.replace(invite.index, with: Self.entryLine(phone, blob: key.blob))
            try write(lines.bytes, to: target, mode: current.mode)
            return .added(phone)
        }
    }

    /// confirm turns request `id` into its phone entry, the entry taking the request's id. A request past its deadline is
    /// removed and refused; a key that meanwhile reached a line agterm did not write ends it, and one agterm installed
    /// meanwhile keeps that entry.
    public func confirm(_ id: UUID, now: () -> Date = Date.init) throws -> Addition {
        guard let target = try resolve(creating: false) else { throw Failure.confirmationEnded }
        return try locked(target) {
            guard let current = try read(target) else { throw Failure.confirmationEnded }
            var lines = AuthorizedKeysLines(current.bytes)
            let now = now()
            guard let pending = lines.pendings.first(where: { $0.phone.id == id }) else { throw Failure.confirmationEnded }
            let matches = lines.entries(with: pending.blob)
            if pending.phone.expires <= now || !matches.isEmpty {
                lines.removePendings { $0.phone.id == id }
                try write(lines.bytes, to: target, mode: current.mode)
                if pending.phone.expires <= now { throw Failure.confirmationExpired }
                guard let phone = matches.first?.phone, !matches.contains(where: { $0.phone == nil }) else {
                    throw Failure.keyAddedElsewhere
                }
                return .alreadyAdded(phone)
            }
            let phone = AuthorizedPhone(id: id, paired: Self.day(now), name: pending.phone.name)
            lines.replace(pending.index, with: Self.entryLine(phone, blob: pending.blob))
            try write(lines.bytes, to: target, mode: current.mode)
            return .added(phone)
        }
    }

    /// decline removes request `id`; false when it was already gone, a confirmed one included.
    @discardableResult
    public func decline(_ id: UUID) throws -> Bool {
        guard let target = try resolve(creating: false) else { return false }
        return try locked(target) {
            guard let current = try read(target) else { return false }
            var lines = AuthorizedKeysLines(current.bytes)
            guard lines.removePendings(where: { $0.phone.id == id }) > 0 else { return false }
            try write(lines.bytes, to: target, mode: current.mode)
            return true
        }
    }

    /// Confirmation is where request `id` for one key stands, read by the redeem that wrote it while it waits.
    public enum Confirmation: Equatable, Sendable {
        case waiting(PendingPhone)
        case added(AuthorizedPhone)
        /// alreadyAdded is the key on an entry agterm wrote under another id while the request waited.
        case alreadyAdded(AuthorizedPhone)
        /// ended covers a decline, an expiry and a key that reached a line agterm did not write.
        case ended
    }

    /// confirmation reads request `id`'s state from one read of the file.
    public func confirmation(_ id: UUID, key: PhoneKey) throws -> Confirmation {
        guard let target = try resolve(creating: false), let current = try read(target) else { return .ended }
        let lines = AuthorizedKeysLines(current.bytes)
        if let pending = lines.pendings.first(where: { $0.phone.id == id }) { return .waiting(pending.phone) }
        if let phone = lines.phones.first(where: { $0.id == id }) { return .added(phone) }
        let matches = lines.entries(with: key.blob)
        guard let phone = matches.first?.phone, !matches.contains(where: { $0.phone == nil }) else { return .ended }
        return .alreadyAdded(phone)
    }

    /// confirmWindow is how long a phone's request waits for the host's answer.
    public static let confirmWindow: TimeInterval = 120

    /// randomDigits draws the six digits a request shows on the host and the phone.
    public static func randomDigits() -> String {
        String(format: "%06d", Int.random(in: 0..<1_000_000))
    }

    static let requestMarker = "#agterm-confirm"
    static let confirmFlag = "confirm"

    // a comment line, so sshd never reads the key on it
    static func requestLine(_ pending: PendingPhone, blob: Data) -> Data {
        let marker = "\(requestMarker):\(pending.id.uuidString.lowercased()):\(Int(pending.expires.timeIntervalSince1970)):\(pending.digits)"
        return Data("\(marker) \(PhoneKey.type) \(blob.base64EncodedString()) \(pending.name)".utf8)
    }

    static func entryLine(_ phone: AuthorizedPhone, blob: Data) -> Data {
        Data("\(options) \(PhoneKey.type) \(blob.base64EncodedString()) \(comment(phone))".utf8)
    }

    static let inviteMarker = "agterm-pairing"

    static func inviteOptions(redeemer: String, id: UUID) -> String {
        "restrict,command=\"'\(redeemer)' phone redeem \(id.uuidString.lowercased())\""
    }

    // UTC with `Z`, which OpenSSH reads from 9.1; an invite is issued only by sshd 9.3 or later, see `matchedConfig`
    static func expiryText(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMddHHmmss'Z'"
        return format.string(from: date)
    }

    /// cleanName drops control characters, whitespace and quotes: the name ends agterm's marker comment, which must stay
    /// one unquoted field for the entry to read back as agterm's.
    public static func cleanName(_ name: String) -> String {
        let dropped = CharacterSet.controlCharacters.union(.whitespacesAndNewlines).union(CharacterSet(charactersIn: "\"'`‘’“”"))
        return String(String(String.UnicodeScalarView(name.unicodeScalars.filter { !dropped.contains($0) })).prefix(nameLimit))
    }

    static let nameLimit = 64

    static func comment(_ phone: AuthorizedPhone) -> String {
        "\(marker):\(phone.id.uuidString.lowercased()):\(phone.paired):\(phone.name)"
    }

    static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: - file access

    // the real file the edit replaces, nil when it does not exist and `creating` is false. A symlink is followed to a
    // target this user owns, so the link stays; a dangling one is refused and left as it is
    private func resolve(creating: Bool) throws -> URL? {
        var info = stat()
        if lstat(file.path, &info) == 0 {
            guard let real = Self.realPath(file.path) else {
                if info.st_mode & S_IFMT == S_IFLNK { throw Failure.danglingLink(file.path) }
                throw Failure.io("cannot resolve \(file.path): \(Self.errorText())")
            }
            let target = URL(fileURLWithPath: real)
            var owner = stat()
            guard stat(target.path, &owner) == 0 else { throw Failure.io("cannot read \(target.path): \(Self.errorText())") }
            guard owner.st_uid == getuid() else { throw Failure.notOwned(target.path) }
            return target
        }
        guard errno == ENOENT else { throw Failure.io("cannot read \(file.path): \(Self.errorText())") }
        let parent = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            guard creating else { return nil }
            do {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                throw Failure.io("cannot create \(parent.path): \(error.localizedDescription)")
            }
        }
        guard let real = Self.realPath(parent.path) else { throw Failure.io("cannot resolve \(parent.path): \(Self.errorText())") }
        let target = URL(fileURLWithPath: real).appendingPathComponent(file.lastPathComponent)
        guard creating || FileManager.default.fileExists(atPath: target.path) else { return nil }
        return target
    }

    // one lock file beside the target, shared by every writer and never removed: a later writer would lock a new inode
    private func locked<T>(_ target: URL, _ body: () throws -> T) throws -> T {
        let path = target.path + ".agterm-lock"
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.io("cannot open \(path): \(Self.errorText())") }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw Failure.io("cannot lock \(path): \(Self.errorText())") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private func read(_ target: URL) throws -> (bytes: Data, mode: mode_t)? {
        var info = stat()
        guard stat(target.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw Failure.io("cannot read \(target.path): \(Self.errorText())")
        }
        do {
            return (try Data(contentsOf: target), info.st_mode & 0o777)
        } catch {
            throw Failure.io("cannot read \(target.path): \(error.localizedDescription)")
        }
    }

    // a temporary file beside the target, then a rename over it, so sshd never reads half a file
    private func write(_ bytes: Data, to target: URL, mode: mode_t) throws {
        var template = Array(target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).agterm-XXXXXX").path.utf8CString)
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw Failure.io("cannot write beside \(target.path): \(Self.errorText())") }
        let temporary = String(decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        var renamed = false
        defer {
            if !renamed { unlink(temporary) }
        }
        let written = bytes.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let count = Foundation.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        let synced = written && fchmod(fd, mode) == 0 && fsync(fd) == 0
        let error = Self.errorText()
        close(fd)
        guard synced else { throw Failure.io("cannot write \(temporary): \(error)") }
        guard rename(temporary, target.path) == 0 else { throw Failure.io("cannot replace \(target.path): \(Self.errorText())") }
        renamed = true
    }

    private static func errorText() -> String { String(cString: strerror(errno)) }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// AuthorizedKeysLines is an `authorized_keys` file split on line feeds with every byte kept, a CR included.
struct AuthorizedKeysLines {
    /// Entry is a line holding a key; `phone` is set only on a line agterm wrote.
    struct Entry {
        let index: Int
        let blob: Data
        let phone: AuthorizedPhone?
    }

    private var lines: [Data]
    private var endsWithNewline: Bool

    init(_ bytes: Data) {
        var parts = bytes.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        endsWithNewline = bytes.last == 0x0A
        if endsWithNewline || bytes.isEmpty { parts.removeLast() }
        lines = parts
    }

    var bytes: Data {
        var out = Data(lines.joined(separator: [0x0A]))
        if endsWithNewline, !lines.isEmpty { out.append(0x0A) }
        return out
    }

    var phones: [AuthorizedPhone] { entries.compactMap(\.phone) }

    func entries(with blob: Data) -> [Entry] { entries.filter { $0.blob == blob } }

    mutating func append(_ line: Data) {
        lines.append(line)
        endsWithNewline = true
    }

    mutating func removePhone(_ id: UUID) -> (AuthorizedPhone, Data)? {
        guard let entry = entries.first(where: { $0.phone?.id == id }), let phone = entry.phone else { return nil }
        let wasLast = entry.index == lines.count - 1
        lines.remove(at: entry.index)
        // the line before a removed last line keeps the LF that ended it, even when the removed one had none
        if wasLast { endsWithNewline = !lines.isEmpty }
        return (phone, entry.blob)
    }

    /// Invite is a pairing row agterm wrote: its id, the deadline its comment carries, and whether a redeem only records
    /// a request.
    struct Invite {
        let index: Int
        let id: UUID
        let expires: Date
        let confirm: Bool
    }

    var invites: [Invite] {
        lines.enumerated().compactMap { index, line in
            let fields = Self.fields(String(decoding: line, as: UTF8.self))
            guard fields.count == 4, fields[1] == "ssh-ed25519" else { return nil }
            let marker = fields[3].split(separator: ":").map(String.init)
            guard marker.count == 3 || (marker.count == 4 && marker[3] == AuthorizedPhones.confirmFlag),
                  marker[0] == AuthorizedPhones.inviteMarker, let id = UUID(uuidString: marker[1]),
                  let deadline = TimeInterval(marker[2]),
                  let shape = fields[0].wholeMatch(of: /restrict,command="'\/[^'"\\]+' phone redeem ([0-9a-f-]{36})",expiry-time="\d{14}Z"/),
                  UUID(uuidString: String(shape.1)) == id else { return nil }
            return Invite(index: index, id: id, expires: Date(timeIntervalSince1970: deadline), confirm: marker.count == 4)
        }
    }

    /// Pending is a request row agterm wrote: the request and its key.
    struct Pending {
        let index: Int
        let phone: PendingPhone
        let blob: Data
    }

    var pendings: [Pending] {
        lines.enumerated().compactMap { index, line in
            let fields = Self.fields(String(decoding: line, as: UTF8.self))
            guard fields.count == 4, fields[1] == PhoneKey.type, let blob = Data(base64Encoded: fields[2]),
                  PhoneKey.isValidBlob(blob) else { return nil }
            let marker = fields[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard marker.count == 4, marker[0] == AuthorizedPhones.requestMarker, let id = UUID(uuidString: marker[1]),
                  let deadline = TimeInterval(marker[2]), marker[3].count == 6,
                  marker[3].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            let phone = PendingPhone(id: id, name: fields[3], digits: marker[3], expires: Date(timeIntervalSince1970: deadline))
            return Pending(index: index, phone: phone, blob: blob)
        }
    }

    /// removeInvites drops the invite rows `matching` selects and returns how many went.
    @discardableResult
    mutating func removeInvites(where matching: (Invite) -> Bool) -> Int {
        remove(Set(invites.filter(matching).map(\.index)))
    }

    /// removePendings drops the request rows `matching` selects and returns how many went.
    @discardableResult
    mutating func removePendings(where matching: (Pending) -> Bool) -> Int {
        remove(Set(pendings.filter(matching).map(\.index)))
    }

    private mutating func remove(_ doomed: Set<Int>) -> Int {
        guard !doomed.isEmpty else { return 0 }
        let wasLast = doomed.contains(lines.count - 1)
        lines = lines.enumerated().filter { !doomed.contains($0.offset) }.map(\.element)
        if wasLast { endsWithNewline = !lines.isEmpty }
        return doomed.count
    }

    mutating func replace(_ index: Int, with line: Data) { lines[index] = line }

    /// upgradePhones swaps `legacyOptions` for `options` on each phone line holding `blob`: whether any line changed,
    /// nil when there is none.
    mutating func upgradePhones(_ blob: Data) -> Bool? {
        let phones = entries(with: blob).filter { $0.phone != nil }
        guard !phones.isEmpty else { return nil }
        var changed = false
        for entry in phones {
            var line = lines[entry.index]
            // the options are the line's first field, so their first occurrence is that field
            guard Self.fields(String(decoding: line, as: UTF8.self)).first == AuthorizedPhones.legacyOptions,
                  let range = line.firstRange(of: Data(AuthorizedPhones.legacyOptions.utf8)) else { continue }
            line.replaceSubrange(range, with: Data(AuthorizedPhones.options.utf8))
            lines[entry.index] = line
            changed = true
        }
        return changed
    }

    fileprivate var entries: [Entry] {
        lines.enumerated().compactMap { index, line in
            let fields = Self.fields(String(decoding: line, as: UTF8.self))
            guard let blob = Self.key(in: fields) else { return nil }
            return Entry(index: index, blob: blob, phone: Self.phone(fields))
        }
    }

    // fields split on spaces and tabs outside double quotes, which an options field may contain. Scalars, not
    // characters: a name opening with a combining mark would fuse with the space before it
    static func fields(_ line: String) -> [String] {
        var fields: [String] = []
        var current = String.UnicodeScalarView()
        var quoted = false
        var escaped = false
        for scalar in line.unicodeScalars {
            if escaped {
                current.append(scalar)
                escaped = false
            } else if scalar == "\\", quoted {
                current.append(scalar)
                escaped = true
            } else if scalar == "\"" {
                current.append(scalar)
                quoted.toggle()
            } else if !quoted, scalar == " " || scalar == "\t" || scalar == "\r" {
                if !current.isEmpty { fields.append(String(current)) }
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty { fields.append(String(current)) }
        return fields
    }

    // the first field that decodes to a key blob of the type named just before it, after options or none
    private static func key(in fields: [String]) -> Data? {
        guard !(fields.first?.hasPrefix("#") ?? true) else { return nil }
        for position in 1..<min(fields.count, 3) {
            guard let blob = Data(base64Encoded: fields[position]) else { continue }
            var reader = SSHWireReader(blob)
            if reader.string() == Data(fields[position - 1].utf8) { return blob }
        }
        return nil
    }

    // only the exact shape agterm writes, so a foreign line that merely contains the marker text stays foreign
    private static func phone(_ fields: [String]) -> AuthorizedPhone? {
        guard fields.count == 4, [AuthorizedPhones.options, AuthorizedPhones.legacyOptions].contains(fields[0]),
              fields[1] == PhoneKey.type,
              let blob = Data(base64Encoded: fields[2]), PhoneKey.isValidBlob(blob) else { return nil }
        let parts = fields[3].unicodeScalars.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
            .map { String(Substring($0)) }
        guard parts.count == 4, parts[0] == AuthorizedPhones.marker, let id = UUID(uuidString: parts[1]),
              parts[2].range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, !parts[3].isEmpty
        else { return nil }
        return AuthorizedPhone(id: id, paired: parts[2], name: parts[3])
    }
}
