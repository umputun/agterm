import Foundation

/// Reads and writes `AppSettings` as JSON in the same directory as the workspace snapshot, so the
/// `AGTERM_STATE_DIR` test override applies. Mirrors `PersistenceStore`: `load()` never throws to the
/// caller, `save(_:)` writes atomically (temp file then replace).
public struct SettingsStore {
    private let directory: URL
    private let fileName = "settings.json"

    private var fileURL: URL { directory.appendingPathComponent(fileName) }

    /// Creates a store rooted at `directory`, defaulting to the app's Application Support directory — the
    /// same root `PersistenceStore` uses.
    public init(directory: URL = PersistenceStore.defaultDirectory) {
        self.directory = directory
    }

    /// Loads the settings, recovering the seeded default on any failure (missing file, unreadable data,
    /// corrupt JSON) so a fresh install opens on the agterm theme rather than ghostty's built-in. An
    /// existing file decodes as-is — an absent `theme` key stays nil = ghostty built-in, so an existing
    /// user is never silently re-themed.
    public func load() -> AppSettings { loadChecked().settings }

    /// loadChecked loads like `load()`. `restoreModeKnown` is false when the file exists but can't be read or
    /// decoded, or names a mode this build does not know. A missing file or key still has a known mode.
    public func loadChecked() -> (settings: AppSettings, restoreModeKnown: Bool) {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return (Self.seededDefault, true)
        } catch {
            return (Self.seededDefault, false)
        }
        guard var settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return (Self.seededDefault, false)
        }
        settings.migrateRestoreMode()
        // `RestoreMode` decodes an unknown value to `none`, so only the raw string tells the two apart
        let rawMode = try? JSONDecoder().decode(RawRestoreMode.self, from: data).restoreMode
        return (settings, rawMode.map { RestoreMode(rawValue: $0) != nil } ?? true)
    }

    private struct RawRestoreMode: Decodable {
        let restoreMode: String?
    }

    /// The defaults a fresh install starts from: `AppSettings()` with the app's default theme seeded.
    private static var seededDefault: AppSettings { AppSettings(theme: AppSettings.defaultTheme) }

    /// Writes the settings atomically, creating the directory if needed.
    public func save(_ settings: AppSettings) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var settings = settings
        settings.migrateRestoreMode()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try data.write(to: fileURL, options: .atomic)
    }
}
