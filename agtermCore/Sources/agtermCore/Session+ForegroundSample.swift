import Foundation

extension Session {
    /// launchDirectory is where the next launch starts `pane`, the main pane's directory for a split whose shell
    /// never reported one.
    public func launchDirectory(of pane: StatusPane) -> String { cwd(for: pane == .right ? .right : .left) }

    /// hasForegroundSample says whether `pane`'s captured command came from `recordForegroundSample`.
    public func hasForegroundSample(_ pane: StatusPane) -> Bool { sampledDirectory(of: pane) != nil }

    /// recordForegroundSample stores the program a running pane was seen executing, so a launch after a crash starts
    /// it again; nil clears the slot. Pass only a program running in `launchDirectory(of:)`. Returns whether the slot
    /// changed: a `cd` alone already hides the old sample from a save, but not from the file.
    public func recordForegroundSample(_ argv: [String]?, pane: StatusPane) -> Bool {
        // a sample is read off the main actor, so its split may have closed meanwhile
        guard let block = terminal(of: pane) else { return false }
        let before = (block.foregroundCommand, block.sampledDirectory)
        block.foregroundCommand = argv
        if argv != nil { block.sampledDirectory = launchDirectory(of: pane) }
        return before != (argv, block.sampledDirectory)
    }

    /// savedForegroundCommand is the captured command a save writes for `pane`. A sampled one is left out once the
    /// pane has moved to another directory, since the launch would start it there.
    func savedForegroundCommand(of pane: StatusPane) -> [String]? {
        if let sampled = sampledDirectory(of: pane), sampled != launchDirectory(of: pane) { return nil }
        return foregroundCommand(of: pane)
    }

    /// dropUnsavedForegroundSamples clears the samples a save left out, so the same command seen again in its
    /// directory counts as a change and is written.
    func dropUnsavedForegroundSamples() {
        for pane in [StatusPane.left, .right] where savedForegroundCommand(of: pane) != foregroundCommand(of: pane) {
            _ = recordForegroundSample(nil, pane: pane)
        }
    }

    private func foregroundCommand(of pane: StatusPane) -> [String]? {
        terminal(of: pane)?.foregroundCommand
    }

    private func sampledDirectory(of pane: StatusPane) -> String? {
        terminal(of: pane)?.sampledDirectory
    }

    private func terminal(of pane: StatusPane) -> TerminalBlock? {
        switch pane {
        case .left: untrackedTerminal
        case .right: untrackedSplitTerminal
        case .scratch: nil
        }
    }
}
