import ArgumentParser
import agtermCore
import Foundation

/// `agtermctl phone` installs and removes the keys of phones allowed to reach this host over ssh. It edits this user's
/// own `~/.ssh/authorized_keys` directly and never goes through the control socket.
struct Phone: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Phones allowed to reach this host over ssh.",
        subcommands: [Add.self, List.self, Remove.self]
    )

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install a phone's public key and print the pairing code it scans.",
            discussion: """
            Installs one restricted entry in ~/.ssh/authorized_keys: a shell with a terminal, no port, agent or X11 \
            forwarding. The pairing code names the address and port to dial and the fingerprints of this host's keys \
            that answered there; when none did, it prints the fingerprints to check and enter by hand instead.
            """)
        @Argument(help: "The phone's public key, ecdsa-sha2-nistp256; read from stdin when omitted.") var key: String?
        @Option(help: "Name shown for the phone.") var name = "iPhone"
        @Option(help: "Address the phone dials. Default: the Tailscale name, else this host's name.") var address: String?
        @Option(help: "ssh port the phone dials. Default: the port sshd reports, else 22.") var port: Int?
        @Flag(help: "Print JSON.") var json = false

        func validate() throws {
            if let port, !(1...65535).contains(port) { throw ValidationError("--port must be 1 to 65535") }
            if let address, !PairingCode.isDialable(address) { throw ValidationError("--address must be one IP address or DNS name") }
        }

        func run() throws {
            let identity = HostIdentity.current()
            try execute(phones: AuthorizedPhones(file: identity.defaultKeysFile), identity: identity,
                        input: { readLine(strippingNewline: true) }, output: { print($0) })
        }

        func execute(phones: AuthorizedPhones, identity: HostIdentity, input: () -> String?,
                     output: (String) -> Void) throws {
            let dialed = address ?? identity.addresses().first ?? "localhost"
            let config = identity.config(address: dialed, port: port)
            if let refusal = identity.keysFileRefusal(phones.file, config: config) {
                throw SocketClientError(refusal + "; nothing was installed")
            }
            let addition: AuthorizedPhones.Addition
            do {
                addition = try phones.install(key ?? input() ?? "", name: name)
            } catch let refusal as AuthorizedPhones.InstallRefusal {
                throw SocketClientError(refusal.description)
            }
            let pairing = identity.pairing(address: dialed, port: port ?? config?.ports.first ?? 22, config: config)
            output(json ? try Self.json(addition, pairing) : Self.text(addition, pairing))
        }

        static func text(_ addition: AuthorizedPhones.Addition, _ pairing: HostIdentity.Pairing) -> String {
            var lines: [String]
            switch addition {
            case .added(let phone): lines = ["installed \(phone.name)"]
            case .alreadyAdded(let phone): lines = ["\(phone.name) was already installed, paired \(phone.paired)"]
            }
            switch pairing {
            case .code(let code):
                lines.append("pairing code: \(code.url)")
            case let .unconfirmed(reason, fingerprints):
                var line = "no pairing code: \(reason.message)"
                #if os(macOS)
                if case .noListener = reason { line += "; is Remote Login on in System Settings ▸ General ▸ Sharing?" }
                #endif
                lines.append(line)
                if !fingerprints.isEmpty {
                    lines.append("enter the address by hand and check the phone shows one of this host's keys:")
                    lines += fingerprints.map { "  \($0)" }
                }
            }
            return lines.joined(separator: "\n")
        }

        static func json(_ addition: AuthorizedPhones.Addition, _ pairing: HostIdentity.Pairing) throws -> String {
            var object: [String: Any]
            switch addition {
            case .added(let phone): object = ["added": true, "phone": phoneObject(phone)]
            case .alreadyAdded(let phone): object = ["added": false, "phone": phoneObject(phone)]
            }
            switch pairing {
            case .code(let code):
                object["code"] = code.url
                object["fingerprints"] = code.fingerprints
            case let .unconfirmed(reason, fingerprints):
                object["unconfirmed"] = reason.message
                object["fingerprints"] = fingerprints
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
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
