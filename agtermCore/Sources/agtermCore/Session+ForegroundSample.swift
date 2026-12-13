import Foundation

extension Session {
    /// launchDirectory is where the next launch starts `pane`, the main pane's directory for a split whose shell
    /// never reported one.
    public func launchDirectory(of pane: StatusPane) -> String { cwd(for: pane == .right ? .right : .left) }

    /// hasForegroundSample says whether `pane`'s captured command came from `recordForegroundSample`.
    public func hasForegroundSample(_ pane: StatusPane) -> Bool { sampledDirectories[pane] != nil }

    /// recordForegroundSample stores the program a running pane was seen executing, so a launch after a crash starts
    /// it again; nil clears the slot. Pass only a program running in `launchDirectory(of:)`. Returns whether the slot
    /// changed: a `cd` alone already hides the old sample from a save, but not from the file.
    public func recordForegroundSample(_ argv: [String]?, pane: StatusPane) -> Bool {
        let before = (foregroundCommand(of: pane), sampledDirectories[pane])
        switch pane {
        case .left: foregroundCommand = argv
        case .right: splitForegroundCommand = argv
        case .scratch: return false
        }
        if argv != nil { sampledDirectories[pane] = launchDirectory(of: pane) }
        return before != (argv, sampledDirectories[pane])
    }

    /// savedForegroundCommand is the captured command a save writes for `pane`. A sampled one is left out once the
    /// pane has moved to another directory, since the launch would start it there.
    func savedForegroundCommand(of pane: StatusPane) -> [String]? {
        if let sampled = sampledDirectories[pane], sampled != launchDirectory(of: pane) { return nil }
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
        switch pane {
        case .left: foregroundCommand
        case .right: splitForegroundCommand
        case .scratch: nil
        }
    }
}
