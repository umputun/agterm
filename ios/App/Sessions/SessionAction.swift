import agtermCore
import Foundation

enum SessionAction: Equatable {
    case duplicate(UUID, cwd: String)
    case companion(UUID)
    case new(workspace: UUID)
    /// newWorkspace creates the session in the workspace with that name, made first when there is none.
    case newWorkspace(String)

    /// arguments are `agtermctl`'s. On a Mac, `window` names the catalog's window, and the session is made without
    /// moving the Mac's selection.
    func arguments(window: UUID?) -> [String] {
        let words: [String] = switch self {
        case .duplicate(let id, let cwd): ["session", "new", "--after", id.uuidString] + RemoteSession.optionArgument("--cwd", cwd)
        case .companion(let parent): ["session", "new", "--parent", parent.uuidString]
        case .new(let workspace): ["session", "new", "--workspace", workspace.uuidString]
        case .newWorkspace(let name): ["session", "new", "--create-workspace"] + RemoteSession.optionArgument("--workspace-name", name)
        }
        return words + Self.placement(window)
    }

    /// closeArguments close `id` with exactly `companions`, which the host refuses once its group differs.
    /// `window` is the catalog's id on both hosts: agterm-server checks it against its own.
    static func closeArguments(_ id: UUID, window: UUID, companions: [UUID]) -> [String] {
        ["session", "close", "--target", id.uuidString, "--window", window.uuidString]
            + RemoteSession.optionArgument("--expect-companions", companions.map(\.uuidString).joined(separator: ","))
    }

    static func renameArguments(_ id: UUID, window: UUID?) -> [String] {
        ["session", "rename", "--target", id.uuidString] + (window.map { ["--window", $0.uuidString] } ?? [])
    }

    static func flagArguments(_ id: UUID, on: Bool, window: UUID?) -> [String] {
        ["session", "flag", on ? "on" : "off", "--target", id.uuidString] + (window.map { ["--window", $0.uuidString] } ?? [])
    }

    static func runArguments(_ id: UUID, window: UUID, pane: UUID?) -> [String] {
        ["keymap", "run", "--target", id.uuidString, "--window", window.uuidString] + (pane.map { ["--pane-id", $0.uuidString] } ?? [])
    }

    /// snoozeArguments snooze `id` for a preset the host times, or change its wake mode, or both.
    static func snoozeArguments(_ id: UUID, window: UUID?, preset: String?, wake: SnoozeWakeMode?) -> [String] {
        ["session", "snooze", "--target", id.uuidString] + (window.map { ["--window", $0.uuidString] } ?? [])
            + RemoteSession.optionArgument("--for", preset) + RemoteSession.optionArgument("--wake", wake?.rawValue)
    }

    static func unsnoozeArguments(_ id: UUID, window: UUID?) -> [String] {
        ["session", "unsnooze", "--target", id.uuidString] + (window.map { ["--window", $0.uuidString] } ?? [])
    }

    /// panelArguments run `verb` (reload or close) on `window`'s sidebar panel while it is still `page`.
    static func panelArguments(_ verb: String, window: UUID, page: UUID) -> [String] {
        ["sidebar", "panel", verb, "--window", window.uuidString, "--page", page.uuidString]
    }

    private static func placement(_ window: UUID?) -> [String] {
        window.map { ["--window", $0.uuidString, "--no-select"] } ?? []
    }

    enum Reply: Equatable {
        case ok(ControlResult?)
        case refused(String)
        /// unanswered is no response line at all: the request may or may not have reached the app.
        case unanswered
    }

    /// reply reads the host's answer; `host` names it when its `agtermctl` or its running app predates the request.
    static func reply(status: Int32, stdout: String, host: String) -> Reply {
        let tooOld = Reply.refused("agterm on \(host) is too old for this. Update or restart it there.")
        if RemoteCommandResult(status: status, stdout: stdout, stderr: "").refusedArguments { return tooOld }
        let line = stdout.split(separator: "\n").last
        guard let response = line.flatMap({ try? JSONDecoder().decode(ControlResponse.self, from: Data($0.utf8)) }) else {
            return .unanswered
        }
        if [Command.keymapRunPane, .sessionCloseChecked, .sessionSnooze, .sessionUnsnooze].contains(where: response.refusesUnknown) { return tooOld }
        return response.ok ? .ok(response.result) : .refused(response.error ?? "The host refused.")
    }
}
