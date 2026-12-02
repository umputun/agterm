import CryptoKit
import Foundation
import NIOSSH

/// LinkError is why a connection to a host, or one channel on it, ended or never started.
enum LinkError: Error, Equatable, Sendable {
    /// timedOut names the step that ran past its deadline: connect, open or run.
    case timedOut(String)
    /// refused names the request the host refused: channel, pty or exec.
    case refused(String)
    case channelLimit(ChannelKind)
    /// hostKeyChanged carries the fingerprint the host presented instead of the pinned key.
    case hostKeyChanged(presented: String)
    /// hostKeyNotInCode carries the fingerprint a host being paired presented, which its code did not list.
    case hostKeyNotInCode(presented: String)
    case keyRefused
    /// presenceNeeded means Face ID or the passcode was not given, so the key could not sign.
    case presenceNeeded
    case overflow
    case closed(String)

    /// waitsForUser is true for an end that dialing again cannot fix until the user acts.
    var waitsForUser: Bool {
        switch self {
        case .hostKeyChanged, .hostKeyNotInCode, .keyRefused, .presenceNeeded: true
        default: false
        }
    }
}

/// HostKeyFingerprint computes ssh-keygen's `SHA256:` fingerprint of a public key.
enum HostKeyFingerprint {
    static func sha256(_ key: NIOSSHPublicKey) -> String {
        let fields = String(openSSHPublicKey: key).split(separator: " ")
        let blob = fields.count > 1 ? Data(base64Encoded: String(fields[1])) ?? Data() : Data()
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
    }
}
