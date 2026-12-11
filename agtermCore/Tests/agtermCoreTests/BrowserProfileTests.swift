import Foundation
import Testing
@testable import agtermCore

struct BrowserProfileTests {
    private static func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-browser-profile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test(arguments: ["", "not-a-uuid", "123", "00000000-0000-0000-0000-000000000000",
                      "00000000-0000-0000-0000-000000000001"])
    func aMalformedFileIsAnErrorAndStaysAsItWas(_ content: String) throws {
        let dir = try Self.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(BrowserProfile.filename)
        try Data(content.utf8).write(to: file)

        #expect(throws: BrowserProfile.Failure.malformed(file.path)) { try BrowserProfile(directory: dir).identifier() }
        #expect(throws: BrowserProfile.Failure.malformed(file.path)) { try BrowserProfile(directory: dir).existingIdentifier() }
        #expect(try Data(contentsOf: file) == Data(content.utf8))
    }

    // a lookup that fails for lack of search permission is not a missing profile
    @Test func aProfileBehindAnUnsearchableDirectoryIsAnErrorNotAMissingProfile() throws {
        let dir = try Self.directory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let profile = BrowserProfile(directory: dir)
        let id = try profile.identifier()
        let file = dir.appendingPathComponent(BrowserProfile.filename)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dir.path)

        #expect(throws: BrowserProfile.Failure.unreadable(file.path)) { try profile.existingIdentifier() }
        #expect(throws: BrowserProfile.Failure.unreadable(file.path)) { try profile.identifier() }

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        #expect(try profile.existingIdentifier() == id)
    }
}
