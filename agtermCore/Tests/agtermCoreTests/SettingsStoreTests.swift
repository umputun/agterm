import Foundation
import Testing
@testable import agtermCore

/// Class suite so `init`/`deinit` create and tear down a unique temp directory per test — no
/// shared on-disk state, no Application Support pollution.
@MainActor
final class SettingsStoreTests {
    private let directory: URL
    private let store: SettingsStore

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-settings-\(UUID().uuidString)")
        store = SettingsStore(directory: directory)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private var fileURL: URL { directory.appendingPathComponent("settings.json") }

    @Test(arguments: [
        (#"{"restoreRunningCommand":true}"#, RestoreMode.rerun),
        (#"{"restoreRunningCommand":false}"#, RestoreMode.none),
        (#"{}"#, RestoreMode.none),
        (#"{"restoreMode":"future"}"#, RestoreMode.none),
    ])
    func loadMigratesRestoreMode(json: String, expected: RestoreMode) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: fileURL)
        let settings = store.load()
        #expect(settings.restoreMode == expected)
        #expect(settings.restoreRunningCommand == nil)
    }

    // a broken settings file read as a chosen `none`, and the launch reap ended every detached Live shell
    @Test(arguments: [
        (#"{}"#, true),
        (#"{"restoreRunningCommand":true}"#, true),
        (#"{"restoreMode":"none"}"#, true),
        (#"{"restoreMode":"Live"}"#, false),
        (#"{"restoreMode":"live",}x"#, false),
    ])
    func loadCheckedTellsAChosenModeFromABrokenFile(json: String, known: Bool) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: fileURL)
        #expect(store.loadChecked().restoreModeKnown == known)
    }

    @Test func loadCheckedTellsAMissingFileFromAnUnreadableOne() throws {
        #expect(store.loadChecked().restoreModeKnown)
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
        #expect(!store.loadChecked().restoreModeKnown)
    }
}
