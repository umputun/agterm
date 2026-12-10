import Foundation

/// ForwardedPage is a loopback URL on a remote host as this Mac reaches it: the forward targets the origin's
/// host and port, and the URL keeps its host and changes only the port, so TLS checks the name the page was opened
/// with.
public struct ForwardedPage: Equatable, Sendable {
    /// host is the loopback host both ends of the forward use: the URL's own, or `localhost` for a name under it,
    /// which ssh may not resolve.
    public let host: String
    public let port: Int
    private let components: URLComponents

    public init?(_ text: String) {
        guard HtmlSource.namesLoopback(text), let url = HtmlSource.webURL(text), let host = HtmlOrigin(url)?.host,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased() else { return nil }
        self.host = HtmlSource.isLocalhostName(text) ? "localhost" : host
        port = components.port ?? (scheme == "https" ? 443 : 80)
        self.components = components
    }

    /// spec is the `-L` argument forwarding `localPort` on this Mac to the page's port on the origin.
    public func spec(localPort: Int) -> String {
        let address = host.contains(":") ? "[\(host)]" : host
        return "\(address):\(localPort):\(address):\(port)"
    }

    /// url is the page's URL at `localPort` on this Mac.
    public func url(localPort: Int) -> URL? {
        var local = components
        local.port = localPort
        return local.url
    }
}
