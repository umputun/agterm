import ArgumentParser
import agtermCore
import Foundation
import QRCodeGenerator

/// `agtermctl phone` pairs the phones allowed to reach this host over ssh and lists or removes them. It edits this
/// user's own `~/.ssh/authorized_keys` directly and never goes through the control socket.
struct Phone: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Phones allowed to reach this host over ssh.",
        subcommands: [Pair.self, Redeem.self, List.self, Remove.self, Push.self, Upgrade.self]
    )

    struct Pair: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show a code the agterm iPhone app scans to pair, and confirm the phone that scans it.",
            discussion: """
            The code holds a throwaway login that sshd accepts for five minutes, only to ask for the phone's own key as \
            one restricted entry in ~/.ssh/authorized_keys; the first phone to do so uses it up. The phone is added only \
            once you confirm it here, after checking that the phone shows the same six digits; any other answer, no \
            answer within two minutes, or Ctrl-C declines it. Needs a terminal. Refused when sshd runs a ForceCommand for this user; a \
            ForceCommand matching only some client addresses cannot be seen here, so pair only through an sshd without one. \
            Only the sshd on the code's port is checked: any other sshd reading the same keys file must also honor the \
            code's command and refuse it tunnels. For an ssh server other than the system one, such as Homebrew's \
            OpenSSH, name it with --sshd and, when it runs with -f, its --sshd-config; pass --port when its port comes \
            from -p or a ListenAddress. Pairing checks the policy of the config named, so it must be the one the \
            listener runs, with no -o overriding it.
            """)
        @Option(help: "Address the phone dials. Default: the Tailscale name, else this host's name.") var address: String?
        @Option(help: "ssh port the phone dials. Default: the port sshd reports, else 22.") var port: Int?
        @Option(help: "Absolute path of the sshd serving the code's port. Default: the system sshd.") var sshd: String?
        @Option(help: "Absolute path of the config that sshd runs with. Default: that sshd's own.") var sshdConfig: String?
        @Flag(help: "Also print the code as text, for a phone without a camera; it stays in the terminal's scrollback.")
        var showCode = false

        func validate() throws {
            if let port, !PairingSshd.ports.contains(port) { throw ValidationError("--port must be 1 to 65535") }
            if let address, !PairingCode.isDialable(address) { throw ValidationError("--address must be one IP address or DNS name") }
            if let sshd, let problem = PairingSshd.programProblem(sshd) { throw ValidationError("--sshd: \(problem)") }
            if let sshdConfig, let problem = PairingSshd.configProblem(sshdConfig) { throw ValidationError("--sshd-config: \(problem)") }
        }

        func run() throws {
            let identity = HostIdentity.current()
            let store = AuthorizedPhones(file: identity.defaultKeysFile)
            guard let redeemer = Bundle.main.executableURL?.resolvingSymlinksInPath().path else {
                throw SocketClientError("cannot tell where agtermctl is installed")
            }
            try execute(Context(identity: identity, store: store, redeemer: redeemer),
                        output: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) })
        }

        /// Context is what a pairing touches, replaceable in tests: the host, its keys file, the redeem path and time.
        struct Context {
            let identity: HostIdentity
            let store: AuthorizedPhones
            let redeemer: String
            var now: () -> Date = Date.init
            var wait: () -> Void = { Thread.sleep(forTimeInterval: 1) }
            var interrupted: (@escaping @Sendable () -> Void) -> Void = Pair.onInterrupt
            var isTerminal: () -> Bool = { isatty(STDIN_FILENO) == 1 }
            /// answer reads one typed line, nil at end of input or once `deadline` passes.
            var answer: (_ deadline: Date) -> String? = { Pair.readAnswer(from: STDIN_FILENO, until: $0) }
        }

        func execute(_ context: Context, output: (String) -> Void) throws {
            guard context.isTerminal() else { throw SocketClientError("phone pair asks you to confirm the phone, so it needs a terminal") }
            var identity = context.identity
            if sshd != nil || sshdConfig != nil { identity = identity.serving(sshd: sshd ?? "sshd", config: sshdConfig) }
            let dialed = address ?? identity.addresses().first ?? "localhost"
            let dialedPort = port ?? identity.config(address: dialed)?.ports.first ?? 22
            let invitation = identity.invite(address: dialed, port: dialedPort, store: context.store,
                                                     redeemer: context.redeemer, confirm: true, now: context.now())
            guard case let .issued(code, invite) = invitation else {
                if case .refused(let reason) = invitation { throw SocketClientError("no pairing code: \(reason)") }
                return
            }
            let store = context.store
            context.interrupted {
                do {
                    try store.removeInvite(invite.id)
                    try store.decline(invite.id)
                } catch {
                    FileHandle.standardError.write(Data((Self.stillValid(invite, error) + "\n").utf8))
                }
            }
            do {
                try show(code, invite, output: output)
                try waitForPhone(invite, context, output: output)
            } catch {
                if context.now() < invite.expires {
                    do {
                        try store.removeInvite(invite.id)
                    } catch let removal {
                        FileHandle.standardError.write(Data((Self.stillValid(invite, removal) + "\n").utf8))
                    }
                }
                _ = try? store.decline(invite.id)
                if let failure = error as? AuthorizedPhones.Failure { throw SocketClientError(failure.message) }
                throw error
            }
        }

        static func stillValid(_ invite: PairingInvite, _ error: Error) -> String {
            let reason = (error as? AuthorizedPhones.Failure)?.message ?? error.localizedDescription
            return "could not remove the pairing code (\(reason)), so it stays valid until \(clock(invite.expires))"
        }

        private func show(_ code: PairingCode, _ invite: PairingInvite, output: (String) -> Void) throws {
            guard let qr = Self.terminalQR(code.url) else { throw SocketClientError("cannot draw the pairing code as a QR code") }
            output(qr.joined(separator: "\n"))
            if showCode { output(code.url) }
            output("""
            Scan this with the agterm app on your iPhone: tap Add a host.
            It connects to \(code.host) port \(code.port) as \(code.user).
            The first phone to scan it before \(Self.clock(invite.expires)) uses it up and waits for you to confirm it here. \
            Ctrl-C cancels it.
            """)
        }

        // an expired invite is removed, then read again: a phone that redeemed it just before the deadline still counts
        private func waitForPhone(_ invite: PairingInvite, _ context: Context, output: (String) -> Void) throws {
            while true {
                let expired = context.now() >= invite.expires
                if expired { try context.store.removeInvite(invite.id) }
                let state = try context.store.inviteState(invite.id)
                if case .confirming(let pending) = state {
                    try confirm(pending, context, output: output)
                    return
                }
                if case .added(let phone) = state {
                    output("added \(phone.name)")
                    return
                }
                if expired { throw SocketClientError("the pairing code expired; run agtermctl phone pair again") }
                if state == .gone {
                    output("the code ended without adding a phone")
                    return
                }
                context.wait()
            }
        }

        // the request stays inert until the answer: a decline, no answer and Ctrl-C all leave the phone out
        private func confirm(_ pending: PendingPhone, _ context: Context, output: (String) -> Void) throws {
            let digits = "\(pending.digits.prefix(3)) \(pending.digits.suffix(3))"
            output("""
            \(pending.name) asks to pair. Check that the phone shows \(digits).
            Add it? Type y and Return to add it; any other answer declines (until \(Self.clock(pending.expires))):
            """)
            let answer = context.answer(pending.expires)
            guard let answer, ["y", "yes"].contains(answer.trimmingCharacters(in: .whitespaces).lowercased()) else {
                try context.store.decline(pending.id)
                output(answer == nil ? "no answer: \(pending.name) was not added" : "declined: \(pending.name) was not added")
                return
            }
            switch try context.store.confirm(pending.id, now: context.now) {
            case .added(let phone): output("added \(phone.name)")
            case .alreadyAdded(let phone): output("\(phone.name) was already added")
            case .awaitingConfirmation: break
            }
        }

        /// readAnswer reads one line from `fd` without its newline: nil at end of input, past 64 bytes, or once
        /// `deadline` passes, so only a whole typed line can approve.
        static func readAnswer(from fd: Int32, until deadline: Date) -> String? {
            var line = Data()
            while true {
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { return nil }
                var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let count = poll(&ready, 1, Int32(min(left, 1) * 1000))
                if count < 0, errno != EINTR { return nil }
                guard count > 0 else { continue }
                var byte: UInt8 = 0
                let read = Foundation.read(fd, &byte, 1)
                if read < 0, errno == EINTR { continue }
                guard read == 1 else { return nil }
                if byte == 0x0A { return String(decoding: line, as: UTF8.self) }
                guard line.count < 64 else { return nil }
                line.append(byte)
            }
        }

        /// terminalQR draws `text` as a QR code two modules per character, black on white whatever the terminal theme; nil
        /// when the text does not fit a QR code.
        static func terminalQR(_ text: String) -> [String]? {
            guard let qr = try? QRCode.encode(text: text, ecl: .medium) else { return nil }
            let quiet = 4
            let range = -quiet..<(qr.size + quiet)
            func dark(_ x: Int, _ y: Int) -> Bool { (0..<qr.size).contains(x) && (0..<qr.size).contains(y) && qr.getModule(x: x, y: y) }
            return stride(from: range.lowerBound, to: range.upperBound, by: 2).map { y in
                let row = range.map { x -> String in
                    switch (dark(x, y), dark(x, y + 1)) {
                    case (true, true): "█"
                    case (true, false): "▀"
                    case (false, true): "▄"
                    case (false, false): " "
                    }
                }
                return "\u{1B}[30;47m" + row.joined() + "\u{1B}[0m"
            }
        }

        static func clock(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(date: .omitted, time: .shortened))
        }

        // ctrl-c and a hangup remove the invite before exiting, so a cancelled code stops working at once
        static func onInterrupt(_ cleanup: @escaping @Sendable () -> Void) {
            for number in [SIGINT, SIGTERM, SIGHUP] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler {
                    cleanup()
                    Foundation.exit(130)
                }
                source.resume()
                signalSources.append(source)
            }
        }

        nonisolated(unsafe) private static var signalSources: [DispatchSourceSignal] = []
    }

    struct Redeem: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install a pairing phone's key; run only by sshd as a pairing login's forced command.",
            shouldDisplay: false)
        @Argument(help: "The invite id.") var invite: String

        /// Request is what the phone sends on stdin: its public key line and its name.
        struct Request: Decodable {
            let key: String
            let name: String
        }

        static let inputLimit = 8192

        func run() throws {
            // a client that never finishes its request must not hold the invite's process open
            alarm(15)
            let input = FileHandle.standardInput.readData(ofLength: Self.inputLimit + 1)
            // the write that follows is not interrupted: a signal between its temporary file and the rename leaves a copy
            alarm(0)
            let store = AuthorizedPhones(file: HostIdentity.current().defaultKeysFile)
            try execute(store: store, input: input, output: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) })
        }

        /// execute redeems with the request the phone sent and closed; `input` past `inputLimit` is refused unread. A
        /// request that needs the host's confirmation prints its digits first, then waits on this connection for the
        /// answer, checking every `pause`, and declines it itself once its deadline passes.
        func execute(store: AuthorizedPhones, input: Data, now: @escaping () -> Date = Date.init,
                     pause: @escaping () -> Void = { Thread.sleep(forTimeInterval: 0.5) }, output: (String) -> Void) throws {
            guard let id = UUID(uuidString: invite) else { throw SocketClientError("not an invite id: \(invite)") }
            guard input.count <= Self.inputLimit else { throw SocketClientError("the request is over \(Self.inputLimit) bytes") }
            guard let request = try? JSONDecoder().decode(Request.self, from: input) else {
                throw SocketClientError("expected {\"key\": ..., \"name\": ...} on stdin")
            }
            do {
                let key = try PhoneKey.parse(request.key)
                switch try store.redeem(id, key: key, name: request.name, now: now) {
                case .added(let phone): try output(json(["added": true, "phone": phoneObject(phone)]))
                case .alreadyAdded(let phone): try output(json(["added": false, "phone": phoneObject(phone)]))
                case .awaitingConfirmation(let pending):
                    try output(json(["confirm": pending.digits, "expires": Int(pending.expires.timeIntervalSince1970)]))
                    try waitForAnswer(pending, key: key, store: store, clock: (now, pause), output: output)
                }
            } catch let refusal as PhoneKey.Refusal {
                throw SocketClientError(refusal.message)
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
        }

        // the request's own deadline plus a margin for the host's clock; a confirm that lands before the decline counts
        private func waitForAnswer(_ pending: PendingPhone, key: PhoneKey, store: AuthorizedPhones,
                                   clock: (now: () -> Date, pause: () -> Void), output: (String) -> Void) throws {
            var declined = false
            while true {
                switch try store.confirmation(pending.id, key: key) {
                case .added(let phone):
                    return try output(json(["added": true, "phone": phoneObject(phone)]))
                case .alreadyAdded(let phone):
                    return try output(json(["added": false, "phone": phoneObject(phone)]))
                case .waiting where !declined:
                    if clock.now() >= pending.expires.addingTimeInterval(2) {
                        try store.decline(pending.id)
                        declined = true
                    } else {
                        clock.pause()
                    }
                case .waiting, .ended:
                    try output(json(["added": false, "confirmed": false]))
                    throw ExitCode(1)
                }
            }
        }

        private func json(_ object: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the phones whose keys agterm installed.")
        @Flag(help: "Print JSON.") var json = false

        func run() throws {
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), book: .standard(),
                        output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, book: PhonePushBook, output: (String) -> Void) throws {
            let list: [AuthorizedPhone]
            do {
                list = try phones.list()
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
            if json {
                let pushed = try enrolled(phones: phones, book: book)
                let objects = list.map { phoneObject($0).merging(["push": pushed.contains($0.id)]) { $1 } }
                let data = try JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])
                output(String(decoding: data, as: UTF8.self))
            } else if list.isEmpty {
                output("no phones")
            } else {
                list.forEach { output("\($0.name)  paired \($0.paired)  \($0.id.uuidString.lowercased())") }
            }
        }

        private func enrolled(phones: AuthorizedPhones, book: PhonePushBook) throws -> Set<UUID> {
            do {
                let entries = try book.entries()
                return Set(try phones.keys().filter { entries[$0.value.base64] != nil }.keys)
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            } catch let failure as PhonePushBook.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove a phone's key entry.",
            discussion: "New logins with that key stop; a connection already open ends when the phone closes it.")
        @Argument(help: "The phone's id, or its name when no other phone has it.") var phone: String

        func run() throws {
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, output: (String) -> Void) throws {
            do {
                let list = try phones.list()
                let byID = UUID(uuidString: phone).flatMap { id in list.first { $0.id == id } }
                let named = list.filter { $0.name == phone }
                guard let target = byID ?? named.first else { throw SocketClientError("no phone \(phone)") }
                if byID == nil, named.count > 1 {
                    throw SocketClientError("several phones are named \(phone); remove one by id: "
                        + named.map { $0.id.uuidString.lowercased() }.joined(separator: ", "))
                }
                guard let removal = try phones.remove(target.id) else { throw SocketClientError("no phone \(phone)") }
                output("removed \(removal.phone.name)")
                if removal.keyRemainsElsewhere {
                    output("its key is still in \(phones.file.path) on a line agterm did not write, so it can still log in")
                }
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }
}

extension Phone {
    struct Push: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "File or clear a paired phone's push registration; run by the agterm iPhone app.",
            discussion: """
            Reads the registration the push relay gave the phone from stdin and files it under the phone's key, so this \
            host can alert that phone when a session waits on you; filing is refused for a key that is not a paired \
            phone's. --clear drops the key's registration.
            """)
        @Option(help: "The phone's public key line.") var key: String
        @Flag(help: "Drop the phone's registration instead of filing one.") var clear = false

        static let inputLimit = 4096

        func run() throws {
            let input = clear ? Data() : FileHandle.standardInput.readData(ofLength: Self.inputLimit + 1)
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), book: .standard(), input: input,
                        output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, book: PhonePushBook, input: Data, output: (String) -> Void) throws {
            guard input.count <= Self.inputLimit else { throw SocketClientError("the registration is over \(Self.inputLimit) bytes") }
            do {
                let phoneKey = try PhoneKey.parse(key)
                if clear {
                    try book.clear(phoneKey.base64)
                    return output("{\"push\":false}")
                }
                let registration = String(decoding: input, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                try book.set(registration, for: phoneKey, phones: phones)
                output("{\"push\":true}")
            } catch let refusal as PhoneKey.Refusal {
                throw SocketClientError(refusal.message)
            } catch let failure as PhonePushBook.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }
}

extension Phone {
    struct Upgrade: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Give a paired phone's key line the current options; run by the agterm iPhone app.",
            discussion: "Prints changed or current. A key that is not a paired phone's is refused.",
            shouldDisplay: false)
        @Option(help: "The phone's public key line.") var key: String

        func run() throws {
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, output: (String) -> Void) throws {
            do {
                guard let upgrade = try phones.upgrade(try PhoneKey.parse(key)) else {
                    throw SocketClientError("this key is not a paired phone's")
                }
                output(upgrade.rawValue)
            } catch let refusal as PhoneKey.Refusal {
                throw SocketClientError(refusal.message)
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }
}

private func phoneObject(_ phone: AuthorizedPhone) -> [String: Any] {
    ["id": phone.id.uuidString.lowercased(), "name": phone.name, "paired": phone.paired]
}
