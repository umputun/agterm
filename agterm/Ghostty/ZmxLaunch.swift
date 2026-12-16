import agtermCore
import Darwin
import Foundation
import os

enum ZmxLaunch {
    typealias Disposition = ZmxSupport.LaunchDisposition

    struct SurfaceSeed: Equatable {
        let command: String
        let initialInput: String?
    }

    struct Runtime {
        let bundleURL: URL
        let environment: [String: String]
        let passwordDatabaseShell: String?
        let commandShell: String?
        let allowDebugOverride: Bool
    }

    /// Whether this pane may be wrapped in a LOCAL zmx daemon; both surface factories gate on it. A remote
    /// session never is — a wrapper would keep its ssh alive inside a surviving daemon after a window
    /// close, with no UI showing it.
    @MainActor
    static func wrapsLocally(mode: RestoreMode, session: Session) -> Bool {
        mode == .live && session.remoteHost == nil
    }

    static let uiTestOptInKey = "AGTERM_UITEST_ENABLE_ZMX"
    static let uiTestBypassReason = "Live sessions are disabled for default UI tests."
    private static let logger = Logger(subsystem: "com.umputun.agterm", category: "ZmxLaunch")

    static var allowDebugOverride: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static func executablePath(bundleURL: URL, environment: [String: String],
                               allowDebugOverride: Bool) -> String {
        if allowDebugOverride, let override = environment["AGTERM_ZMX_PATH"], !override.isEmpty {
            return override
        }
        return bundleURL.appendingPathComponent("Contents/MacOS/zmx").path
    }

    /// sessionHostPath is the helper this app's panes run, so its key names the host they create.
    static var sessionHostPath: String {
        sessionHostExecutablePath(bundleURL: Bundle.main.bundleURL, environment: ProcessInfo.processInfo.environment,
                                  allowDebugOverride: allowDebugOverride)
    }

    static func sessionHostExecutablePath(bundleURL: URL, environment: [String: String],
                                          allowDebugOverride: Bool) -> String {
        if allowDebugOverride, let override = environment["AGTERM_SESSION_HOST_PATH"], !override.isEmpty {
            return override
        }
        return bundleURL.appendingPathComponent("Contents/MacOS/agterm-session-host").path
    }

    @MainActor
    static func liveUnavailableReason(
        bundleURL: URL = Bundle.main.bundleURL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        passwordDatabaseShell: String? = passwordDatabaseLoginShell(),
        commandShell: String?,
        isUITestLaunch: Bool = ContentView.isUITestLaunch,
        allowDebugOverride: Bool = allowDebugOverride
    ) -> String? {
        if isUITestLaunch, environment[uiTestOptInKey] != "1" { return uiTestBypassReason }
        let runtime = Runtime(bundleURL: bundleURL, environment: environment,
                              passwordDatabaseShell: passwordDatabaseShell, commandShell: commandShell,
                              allowDebugOverride: allowDebugOverride)
        return switch configurationResult(runtime: runtime,
                                          paneIdentity: UUID(), baseEnvironment: [:]) {
        case .success: nil
        case .failure(let reason): reason.message
        }
    }

    @MainActor static func configuration(paneIdentity: UUID?, pane: String, environment base: [String: String],
                                         lead: ZmxLeadAttachment? = nil) -> ZmxSupport.Configuration? {
        guard let paneIdentity else {
            logger.error("zmx configuration failed for \(pane, privacy: .public) pane: missing pane identity")
            return nil
        }
        let runtime = Runtime(bundleURL: Bundle.main.bundleURL,
                              environment: ProcessInfo.processInfo.environment,
                              passwordDatabaseShell: passwordDatabaseLoginShell(),
                              commandShell: GhosttyApp.shared.liveCommandShell,
                              allowDebugOverride: allowDebugOverride)
        let result = configurationResult(runtime: runtime, paneIdentity: paneIdentity, baseEnvironment: base,
                                         lead: lead)
        switch result {
        case .success(let configuration): return configuration
        case .failure(let reason):
            logger.error("zmx configuration failed for \(pane, privacy: .public) pane \(paneIdentity.uuidString, privacy: .public): \(reason.message, privacy: .public)")
            return nil
        }
    }

    static func disposition(requested: RestoreMode, active: RestoreMode,
                            configuration: ZmxSupport.Configuration?) -> Disposition {
        ZmxSupport.launchDisposition(requested: requested, active: active, configuration: configuration)
    }

    /// A pending pin wins over the capture and the durable command. `suppressed` consumes both pending slots
    /// without using them and withholds the durable command: the pane's old process may still be running, and
    /// the attach must not start a second copy.
    @MainActor
    static func surfaceSeed(disposition: Disposition, session: Session, pane: StatusPane,
                            denylist: Set<String>, suppressed: Bool = false) -> SurfaceSeed? {
        guard case .wrapped(let configuration) = disposition else { return nil }
        let captured = session.takePendingForegroundCommand(pane: pane)
        let pin = session.takePendingRestoreOverride(pane: pane)
        let pinnedLine = suppressed ? nil : pin.flatMap(CommandRestore.pinnedLine)
        let replay = suppressed || pin != nil ? nil : captured
        let paneCommand: String? = if replay == nil, pin == nil, !suppressed {
            switch pane {
            case .left: session.initialCommand
            case .right: session.splitInitialCommand
            case .scratch: nil
            }
        } else { nil }
        return SurfaceSeed(
            command: ZmxSupport.attachCommand(
                configuration, replaying: replay, creationCommand: pinnedLine, paneCommand: paneCommand,
                denylist: denylist
            ),
            initialInput: nil
        )
    }

    static func passwordDatabaseLoginShell() -> String? {
        guard let entry = getpwuid(getuid()), let ptr = entry.pointee.pw_shell else { return nil }
        let value = String(cString: ptr)
        return value.isEmpty ? nil : value
    }

    static func configurationResult(runtime: Runtime, paneIdentity: UUID,
                                    baseEnvironment: [String: String], lead: ZmxLeadAttachment? = nil)
        -> Result<ZmxSupport.Configuration, ZmxSupport.Rejection> {
        let bundledResources = runtime.bundleURL.appendingPathComponent("Contents/Resources/ghostty").path
        let resources = runtime.environment["GHOSTTY_RESOURCES_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            ?? bundledResources
        let stateDirectory = runtime.environment["AGTERM_STATE_DIR"] ?? PersistenceStore.defaultDirectory.path
        return ZmxSupport.configuration(for: .init(
            zmxExecutablePath: executablePath(bundleURL: runtime.bundleURL, environment: runtime.environment,
                                              allowDebugOverride: runtime.allowDebugOverride),
            passwordDatabaseShell: runtime.passwordDatabaseShell,
            resourcesDirectory: resources,
            stateDirectory: stateDirectory,
            paneIdentity: paneIdentity,
            baseEnvironment: baseEnvironment,
            inheritedZdotdir: runtime.environment["ZDOTDIR"],
            sessionHostExecutablePath: sessionHostExecutablePath(bundleURL: runtime.bundleURL, environment: runtime.environment,
                                                                  allowDebugOverride: runtime.allowDebugOverride),
            lead: lead,
            commandShell: runtime.commandShell
        ))
    }
}
