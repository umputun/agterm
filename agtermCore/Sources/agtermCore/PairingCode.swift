import Foundation

/// PairingCode is what a phone scans from its host: the address it dials, the port, the ssh user and the SHA-256
/// fingerprints of host keys it accepts, as `agterm://host?h=&p=&u=&fp=`, plus `k=`, the seed of a throwaway login
/// key, when it pairs in one scan. With `k` the code is a short-lived credential for this account. `c=1` marks a code
/// whose host confirms each phone; the host's own invite row decides, the flag only tells the phone what to show.
public struct PairingCode: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var user: String
    /// fingerprints are `SHA256:<base64>` values, any of which the phone accepts as the host's key.
    public var fingerprints: [String]
    /// inviteSeed is the 32-byte ed25519 seed of the invite key that may run only `agtermctl phone redeem`.
    public var inviteSeed: Data?
    public var confirm: Bool

    public init(host: String, port: Int = 22, user: String, fingerprints: [String], inviteSeed: Data? = nil, confirm: Bool = false) {
        self.host = host
        self.port = port
        self.user = user
        self.fingerprints = fingerprints
        self.inviteSeed = inviteSeed
        self.confirm = confirm
    }

    /// url is the code's text; the port is left out when it is 22.
    public var url: String {
        var items = [("h", host)]
        if port != 22 { items.append(("p", String(port))) }
        items += [("u", user), ("fp", fingerprints.joined(separator: ","))]
        if let inviteSeed { items.append(("k", inviteSeed.base64EncodedString())) }
        if confirm { items.append(("c", "1")) }
        return "agterm://host?" + items.map { "\($0)=\(Self.encode($1))" }.joined(separator: "&")
    }

    /// init(url:) reads a scanned or typed code; nil unless it names one dialable host, a user, a port in range and at
    /// least one SHA-256 fingerprint, each field once.
    public init?(url text: String) {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "agterm", parts.host == "host" else { return nil }
        let pairs = (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        guard let items = try? Dictionary(pairs, uniquingKeysWith: { _, _ in throw CancellationError() }) else { return nil }
        let fingerprints = (items["fp"] ?? "").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let host = items["h"], Self.isDialable(host), let user = items["u"], !user.isEmpty,
              !user.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              fingerprints.allSatisfy(Self.isFingerprint) else { return nil }
        let port = items["p"].map { Int($0) } ?? 22
        guard let port, (1...65535).contains(port) else { return nil }
        let seed = items["k"].map { Data(base64Encoded: $0) }
        if let seed { guard seed?.count == 32 else { return nil } }
        guard items["c"] == nil || items["c"] == "1" else { return nil }
        self.init(host: host, port: port, user: user, fingerprints: fingerprints, inviteSeed: seed ?? nil, confirm: items["c"] == "1")
    }

    /// isDialable says whether `address` is one IP address or one DNS name, the only things a code names and a probe
    /// dials.
    public static func isDialable(_ address: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, address, &v4) == 1 || inet_pton(AF_INET6, address, &v6) == 1 { return true }
        guard address.utf8.count <= 253 else { return false }
        return address.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    // `SHA256:` and an unpadded base64 SHA-256 digest, as ssh-keygen prints it
    private static func isFingerprint(_ text: String) -> Bool {
        guard text.hasPrefix("SHA256:") else { return false }
        let digest = text.dropFirst(7)
        return Data(base64Encoded: digest + ["", "", "==", "="][digest.count % 4])?.count == 32
    }

    // base64's `+` and `/` and an IPv6 address's `:` all survive as percent escapes, which every URL parser reads back
    private static func encode(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }
}
