import agtermCore
import Foundation
import Security
import Testing
@testable import agterm

struct DeviceKeyTests {
    @Test func theSimulatorKeyIsCreatedOnceAndTheHostAcceptsItsLine() throws {
        let service = "com.umputun.agterm.ios.tests.\(UUID().uuidString)"
        defer {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
        }

        let created = try DeviceKey.loadOrCreate(service: service)
        let loaded = try DeviceKey.loadOrCreate(service: service)

        #expect(loaded.publicKey == created.publicKey)
        #expect(try loaded.privateKey(context: nil).publicKey == created.publicKey)
        #expect(!DeviceKey.needsPresence)
        #expect(created.line.hasPrefix("ecdsa-sha2-nistp256 "))
        #expect(created.line.hasSuffix(" agterm-phone"))
        #expect(throws: Never.self) { try PhoneKey.parse(created.line) }
    }
}
