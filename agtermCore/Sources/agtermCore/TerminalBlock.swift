import Foundation
import Observation

/// TerminalBlock is one shell with its launch, restore and reported state, which move with it when its pane swaps
/// sides or is promoted. `Session` holds one per pane; overlays, backgrounds and status follow a pane too, but
/// `AppStore` still moves those itself.
@Observable
@MainActor
final class TerminalBlock: Identifiable {
    /// id is the pane identity the shell, its daemon and its mailbox are known by; another shell is another block.
    let id: UUID
    var currentCwd: String?
    var title: String?

    /// initialCwd is always set on the main pane's block; `Session.initialCwd` does its observation, since a split's
    /// is not observed.
    @ObservationIgnored var initialCwd: String?
    @ObservationIgnored var surface: (any TerminalSurface)?
    @ObservationIgnored var initialCommand: String?
    @ObservationIgnored var commandWait = false
    @ObservationIgnored var foregroundCommand: [String]? { didSet { sampledDirectory = nil } }
    /// sampledDirectory marks a `foregroundCommand` that `recordForegroundSample` filled, with the directory its
    /// program ran in.
    @ObservationIgnored var sampledDirectory: String?
    @ObservationIgnored var restoreCommand: String?
    @ObservationIgnored var pendingRestoreCommand: String?
    @ObservationIgnored var pendingForegroundCommand: [String]?

    init(id: UUID = UUID(), initialCwd: String? = nil, initialCommand: String? = nil, commandWait: Bool = false) {
        self.id = id
        self.initialCwd = initialCwd
        self.initialCommand = initialCommand
        self.commandWait = commandWait
    }
}
