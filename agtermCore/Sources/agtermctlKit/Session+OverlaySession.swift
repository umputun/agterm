import ArgumentParser
import agtermCore

extension Session.Overlay.Open {
    static let sessionHelp: ArgumentHelp = """
        Show this session's running panes, one or both, in a floating panel instead of running COMMAND (UUID, unique \
        prefix or active). It attaches to them a second time and takes the keyboard and size until it closes; the session \
        goes on. Needs Live sessions. Takes only --size-percent (default \(SessionPanel.defaultSizePercent)), --width, --height, --title-bar and --follow.
        """
    static let titleBarHelp: ArgumentHelp = "With --session, show a bar with the session's title, as the window title bar writes it, and a close button."

    func validateSession() throws {
        guard session != nil else { throw ValidationError("--title-bar requires --session") }
        let allowed = ControlArgs(sizePercent: sizePercent, follow: follow ? true : nil, width: width, height: height, session: session,
                                  titleBar: titleBar ? true : nil)
        guard !block, !companion, !page, operation.opID == nil, try makeRequest().args == options.withWindow(allowed) else {
            throw ValidationError("--session takes only a size, --title-bar and --follow")
        }
        try Session.validateSizePercent(sizePercent)
        try Session.Overlay.validatePoints(width: width, height: height)
    }
}
