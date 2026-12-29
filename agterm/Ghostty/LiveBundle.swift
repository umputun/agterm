import agtermCore
import Foundation
import os
import Security

/// LiveBundle is the app bundle Live panes and their session host run from: one copy of this app in the
/// state directory. An update deletes the installed bundle, and macOS denies Accessibility, Screen Recording
/// and the microphone to a session whose host has no file at its path.
enum LiveBundle {
    private static let logger = Logger(subsystem: "com.umputun.agterm", category: "LiveBundle")

    /// url is current for this app from the first read on. It is the installed bundle in a Debug build, and when
    /// the copy could not be made, so panes still start.
    static let url: URL = {
        let installed = Bundle.main.bundleURL
        #if DEBUG
        // no update deletes a build product, and macOS asks for local network access once per path
        return installed
        #else
        let state = ProcessInfo.processInfo.environment["AGTERM_STATE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? PersistenceStore.defaultDirectory
        let copy = state.appendingPathComponent("host/agterm.app", isDirectory: true)
        if let current = codeHash(installed), codeHash(copy) == current, !BundleRefresh.isUnfinished(copy) { return copy }
        do {
            let executable = Bundle.main.executableURL?.lastPathComponent ?? "agterm"
            try BundleRefresh.replace(copy, with: installed, executable: "Contents/MacOS/\(executable)")
            return copy
        } catch {
            logger.error("live bundle copy failed, using the installed app: \(String(describing: error), privacy: .public)")
            return installed
        }
        #endif
    }()

    /// codeHash covers the main executable, the Info.plist and the seal over every other file.
    private static func codeHash(_ bundle: URL) -> Data? {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    }
}
