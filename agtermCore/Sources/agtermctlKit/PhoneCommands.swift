import ArgumentParser
import agtermCore
import Foundation
import QRCodeGenerator

/// `agtermctl phone` pairs the phones allowed to reach this host over ssh and lists or removes them. It edits this
/// user's own `~/.ssh/authorized_keys` directly and never goes through the control socket.
struct Phone: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Phones allowed to reach this host over ssh.",
        subcommands: [Pair.self, Redeem.self, List.self, Remove.self]
    )

    struct Pair: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show a code the agterm iPhone app scans to pair, and wait until it does.",
            discussion: """
            The code holds a throwaway login that sshd accepts for five minutes, only to install the phone's own key as \
            one restricted entry in ~/.ssh/authorized_keys; the first phone to do so uses it up. Anyone who scans it in that time can add a phone \
            with shell access to this account. Ctrl-C cancels it. Refused when sshd runs a ForceCommand for this user; a \
            ForceCommand matching only some client addresses cannot be seen here, so pair only through an sshd without one. \
            Only the sshd on the code's port is checked: any other sshd reading the same keys file must also honor the \
            code's command and refuse it tunnels.
            """)
        @Option(help: "Address the phone dials. Default: the Tailscale name, else this host's name.") var address: String?
        @Option(help: "ssh port the phone dials. Default: the port sshd reports, else 22.") var port: Int?
        @Flag(help: "Also print the code as text, for a phone without a camera; it stays in the terminal's scrollback.")
        var showCode = false

        func validate() throws {
            if let port, !(1...65535).contains(port) { throw ValidationError("--port must be 1 to 65535") }
            if let address, !PairingCode.isDialable(address) { throw ValidationError("--address must be one IP address or DNS name") }
        }

        func run() throws {
            let identity = HostIdentity.current()
            let store = AuthorizedPhones(file: identity.defaultKeysFile)
            guard let redeemer = Bundle.main.executableURL?.resolvingSymlinksInPath().path else {
                throw SocketClientError("cannot tell where agtermctl is installed")
            }
            try execute(Context(identity: identity, store: store, redeemer: redeemer), output: { print($0); fflush(stdout) })
        }

        /// Context is what a pairing touches, replaceable in tests: the host, its keys file, the redeem path and time.
        struct Context {
            let identity: HostIdentity
            let store: AuthorizedPhones
            let redeemer: String
            var now: () -> Date = Date.init
            var wait: () -> Void = { Thread.sleep(forTimeInterval: 1) }
            var interrupted: (@escaping @Sendable () -> Void) -> Void = Pair.onInterrupt
        }

        func execute(_ context: Context, output: (String) -> Void) throws {
            let dialed = address ?? context.identity.addresses().first ?? "localhost"
            let dialedPort = port ?? context.identity.config(address: dialed)?.ports.first ?? 22
            let invitation = context.identity.invite(address: dialed, port: dialedPort, store: context.store,
                                                     redeemer: context.redeemer, now: context.now())
            guard case let .issued(code, invite) = invitation else {
                if case .refused(let reason) = invitation { throw SocketClientError("no pairing code: \(reason)") }
                return
            }
            let store = context.store
            context.interrupted {
                do {
                    try store.removeInvite(invite.id)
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
            Anyone who scans it before \(Self.clock(invite.expires)) can log in as \(code.user); the first phone uses it up. \
            Ctrl-C cancels it.
            """)
        }

        // an expired invite is removed, then read again: a phone that redeemed it just before the deadline still counts
        private func waitForPhone(_ invite: PairingInvite, _ context: Context, output: (String) -> Void) throws {
            while true {
                let expired = context.now() >= invite.expires
                if expired { try context.store.removeInvite(invite.id) }
                let state = try context.store.inviteState(invite.id)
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
            try execute(store: store, input: input, output: { print($0) })
        }

        /// execute redeems with the request the phone sent and closed; `input` past `inputLimit` is refused unread.
        func execute(store: AuthorizedPhones, input: Data, now: @escaping () -> Date = Date.init, output: (String) -> Void) throws {
            guard let id = UUID(uuidString: invite) else { throw SocketClientError("not an invite id: \(invite)") }
            guard input.count <= Self.inputLimit else { throw SocketClientError("the request is over \(Self.inputLimit) bytes") }
            guard let request = try? JSONDecoder().decode(Request.self, from: input) else {
                throw SocketClientError("expected {\"key\": ..., \"name\": ...} on stdin")
            }
            do {
                let addition = try store.redeem(id, key: try PhoneKey.parse(request.key), name: request.name, now: now)
                let object: [String: Any] = switch addition {
                case .added(let phone): ["added": true, "phone": phoneObject(phone)]
                case .alreadyAdded(let phone): ["added": false, "phone": phoneObject(phone)]
                }
                output(String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self))
            } catch let refusal as PhoneKey.Refusal {
                throw SocketClientError(refusal.message)
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
        }
    }

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the phones whose keys agterm installed.")
        @Flag(help: "Print JSON.") var json = false

        func run() throws {
            try execute(phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile), output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, output: (String) -> Void) throws {
            let list: [AuthorizedPhone]
            do {
                list = try phones.list()
            } catch let failure as AuthorizedPhones.Failure {
                throw SocketClientError(failure.message)
            }
            if json {
                let data = try JSONSerialization.data(withJSONObject: list.map(phoneObject), options: [.sortedKeys])
                output(String(decoding: data, as: UTF8.self))
            } else if list.isEmpty {
                output("no phones")
            } else {
                list.forEach { output("\($0.name)  paired \($0.paired)  \($0.id.uuidString.lowercased())") }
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

private func phoneObject(_ phone: AuthorizedPhone) -> [String: Any] {
    ["id": phone.id.uuidString.lowercased(), "name": phone.name, "paired": phone.paired]
}
