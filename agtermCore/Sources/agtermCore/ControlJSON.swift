import Foundation

/// ControlJSON is any JSON value a caller and a page exchange, carried without interpretation.
public enum ControlJSON: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case integer(Int64)
    /// unsigned holds only integers above `Int64.max`.
    case unsigned(UInt64)
    case number(Double)
    case string(String)
    case array([ControlJSON])
    case object([String: ControlJSON])

    /// maxDepth bounds nesting: requests decode recursively on dispatch threads with 512 KB stacks.
    static let maxDepth = 128
    // `args.params` and `result.value` both sit two keys inside their line
    private static let envelopeDepth = 2

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard decoder.codingPath.count <= Self.maxDepth + Self.envelopeDepth else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "JSON is nested too deeply")
        }
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(UInt64.self) {
            self = .unsigned(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if (try? decoder.unkeyedContainer()) != nil {
            self = .array(try container.decode([ControlJSON].self))
        } else {
            self = .object(try container.decode([String: ControlJSON].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .unsigned(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// isEncodable is false for NaN or an infinity anywhere inside, and for nesting past `maxDepth`: the socket would
    /// fail to encode the reply and close without answering.
    var isEncodable: Bool { isEncodable(depth: 0) }

    private func isEncodable(depth: Int) -> Bool {
        guard depth <= Self.maxDepth else { return false }
        return switch self {
        case .number(let value): value.isFinite
        case .array(let values): values.allSatisfy { $0.isEncodable(depth: depth + 1) }
        case .object(let values): values.values.allSatisfy { $0.isEncodable(depth: depth + 1) }
        case .null, .bool, .integer, .unsigned, .string: true
        }
    }
}

extension KeyedDecodingContainer {
    /// Synthesized `Codable` in this module picks this over the generic form, which reads an explicit null as absent.
    func decodeIfPresent(_: ControlJSON.Type, forKey key: Key) throws -> ControlJSON? {
        guard contains(key) else { return nil }
        return try decodeNil(forKey: key) ? .null : decode(ControlJSON.self, forKey: key)
    }
}
