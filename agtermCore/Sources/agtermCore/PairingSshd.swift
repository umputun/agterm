import Foundation

/// PairingSshd is the Settings ▸ Phones choice of a non-standard ssh server for Add Phone, in place of the system
/// sshd that Remote Login runs. Fields hold what was entered; `resolved` validates them.
public struct PairingSshd: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var program: String
    /// config is empty for that sshd's own default.
    public var config: String
    /// port is empty for the one the config reports.
    public var port: String

    public init(enabled: Bool = false, program: String = "", config: String = "", port: String = "") {
        self.enabled = enabled
        self.program = program
        self.config = config
        self.port = port
    }

    // a missing key takes its default, so an entry without every field still decodes
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        program = try container.decodeIfPresent(String.self, forKey: .program) ?? ""
        config = try container.decodeIfPresent(String.self, forKey: .config) ?? ""
        port = try container.decodeIfPresent(String.self, forKey: .port) ?? ""
    }

    public struct Selection: Equatable, Sendable {
        public let program: String
        public let config: String?
        public let port: Int?
    }

    public enum Resolved: Equatable, Sendable {
        case system
        case custom(Selection)
        case invalid(String)
    }

    public var resolved: Resolved {
        guard enabled else { return .system }
        if let problem = Self.programProblem(program) { return .invalid(problem) }
        if !config.isEmpty, let problem = Self.configProblem(config) { return .invalid(problem) }
        let typed = port.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return .custom(Selection(program: program, config: config.nilIfEmpty, port: nil)) }
        guard let number = Int(typed), Self.ports.contains(number) else { return .invalid("the port must be 1 to 65535") }
        return .custom(Selection(program: program, config: config.nilIfEmpty, port: number))
    }

    public static let ports = 1...65535

    /// programProblem says why `path` cannot be the sshd pairing runs, nil when it can. An absolute path only, so a
    /// mistyped name never resolves to another sshd through PATH.
    public static func programProblem(_ path: String) -> String? {
        guard !path.isEmpty else { return "choose the sshd program" }
        guard path.hasPrefix("/") else { return "the sshd must be an absolute path" }
        return FileManager.default.isExecutableFile(atPath: path) ? nil : "\(path) is not an executable file"
    }

    public static func configProblem(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return "the sshd config must be an absolute path" }
        return FileManager.default.isReadableFile(atPath: path) ? nil : "\(path) cannot be read"
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
