import Foundation

/// Resolves primary shortcuts, alternatives and leaders through the same matcher.
public struct KeybindEngine: Sendable {
    private var matcher: KeybindMatcher
    private let commandsByID: [UUID: CustomCommand]

    public init(keymap: Keymap) {
        let commands = keymap.commands
        commandsByID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var binds: [(Keybind, KeybindTarget)] = []
        var repeating = Set(keymap.builtinRepeating.map(KeybindTarget.builtin))
        for command in commands where !command.shortcut.isEmpty {
            guard let keybinds = parseKeybinds(command.shortcut) else { continue }
            binds += keybinds.map { ($0, .command(command.id)) }
            if command.repeats { repeating.insert(.command(command.id)) }
        }
        for action in Action.bindable {
            if let chord = keymap.equivalent(for: action) {
                binds.append(([chord], .builtin(action)))
            }
            binds += keymap.sequences(for: action).map { ($0, .builtin(action)) }
        }
        matcher = KeybindMatcher(binds, repeating: repeating)
    }

    public enum Outcome: Equatable, Sendable {
        case fired(CustomCommand)
        case firedBuiltin(Action, viaLeader: Bool)
        case armed
        case unmatched
    }

    public mutating func advance(_ chord: Chord) -> Outcome {
        switch matcher.advance(chord) {
        case .fired(.command(let id), _):
            commandsByID[id].map(Outcome.fired) ?? .unmatched
        case .fired(.builtin(let action), let viaLeader):
            .firedBuiltin(action, viaLeader: viaLeader)
        case .armed:
            .armed
        case .unmatched:
            .unmatched
        }
    }

    public var isArmed: Bool { matcher.isArmed }

    /// Look up a fresh press without advancing a pending sequence or arming a leader.
    public func hasBinding(startingWith chord: Chord) -> Bool {
        matcher.hasBinding(startingWith: chord)
    }

    public var isRepeating: Bool { matcher.isRepeating }

    public func isRepeatTail(_ chord: Chord) -> Bool { matcher.isRepeatTail(chord) }

    public mutating func reset() {
        matcher.reset()
    }
}
