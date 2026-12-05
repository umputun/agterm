import CryptoKit
import Foundation
import LocalAuthentication
import NIOSSH
import Security

/// DeviceKey is this iPhone's own ssh key. On a device it lives in the Secure Enclave and signs only after Face ID or
/// the passcode; the simulator has no Secure Enclave and keeps a software key instead.
struct DeviceKey: Sendable {
    static let comment = "agterm-phone"

    let publicKey: NIOSSHPublicKey
    private let stored: Data

    /// line is the public key as authorized_keys holds it.
    var line: String { String(openSSHPublicKey: publicKey) + " " + Self.comment }

    /// needsPresence is true when signing needs an authorized `LAContext`.
    static var needsPresence: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    /// loadOrCreate returns the key kept in the keychain under `service`, creating it on first use.
    static func loadOrCreate(service: String = "com.umputun.agterm.ios.device-key") throws -> DeviceKey {
        let keychain = Keychain(service: service)
        if let stored = try keychain.read() { return try DeviceKey(stored: stored) }
        let stored = try create()
        try keychain.add(stored)
        return try DeviceKey(stored: stored)
    }

    /// privateKey opens the key for one dial; on a device `context` must already be authorized for signing, so the
    /// signature never prompts on the network's event loop.
    func privateKey(context: LAContext?) throws -> NIOSSHPrivateKey {
        #if targetEnvironment(simulator)
        NIOSSHPrivateKey(p256Key: try P256.Signing.PrivateKey(rawRepresentation: stored))
        #else
        NIOSSHPrivateKey(secureEnclaveP256Key: try SecureEnclave.P256.Signing.PrivateKey(
            dataRepresentation: stored, authenticationContext: context))
        #endif
    }

    /// accessControl is the key's policy: usable on this device only, after user presence.
    static func accessControl() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .userPresence], &error) else {
            throw error.map { $0.takeRetainedValue() as Error } ?? KeychainError(status: errSecParam)
        }
        return access
    }

    private init(stored: Data) throws {
        self.stored = stored
        #if targetEnvironment(simulator)
        publicKey = NIOSSHPrivateKey(p256Key: try P256.Signing.PrivateKey(rawRepresentation: stored)).publicKey
        #else
        publicKey = NIOSSHPrivateKey(secureEnclaveP256Key: try SecureEnclave.P256.Signing.PrivateKey(
            dataRepresentation: stored)).publicKey
        #endif
    }

    private static func create() throws -> Data {
        #if targetEnvironment(simulator)
        P256.Signing.PrivateKey().rawRepresentation
        #else
        try SecureEnclave.P256.Signing.PrivateKey(accessControl: accessControl()).dataRepresentation
        #endif
    }
}

/// KeychainError carries the status of a keychain call that failed.
struct KeychainError: Error, Equatable {
    let status: OSStatus
}

/// Keychain keeps one item for this device only. A Secure Enclave key's stored form is an encrypted reference that only
/// this phone's Secure Enclave can use.
struct Keychain {
    let service: String
    var account = "p256"

    func read() throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return result as? Data
    }

    func add(_ data: Data) throws {
        let attributes = query.merging([kSecValueData as String: data,
                                        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    /// write replaces the item, or adds it when there is none.
    func write(_ data: Data) throws {
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound { return try add(data) }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
}
