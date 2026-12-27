import Foundation

/// Decides what agterm does when a terminal hyperlink is clicked (`GHOSTTY_ACTION_OPEN_URL`). A terminal
/// renders UNTRUSTED program output, so an escape-sequence link can carry any scheme. `disposition(for:)`
/// maps a raw link to OPEN a web/mail URL (`NSWorkspace.open`), REVEAL a LOCAL `file://` link in Finder
/// (`NSWorkspace.activateFileViewerSelecting`), or IGNORE anything else. `file://` is revealed, never
/// opened: opening goes through LaunchServices (the Finder double-click path), so a click on
/// `file:///…/X.app` or `.command` would LAUNCH it, while reveal only selects it. A `file://` whose host is
/// NOT this machine is ignored, since `activateFileViewerSelecting` on a remote host can trigger a Finder
/// network/SMB mount. `route(for:mode:origin:)` adds the link-open setting on top: a web link clicked in a
/// pane or the scratch terminal may go to a session overlay instead of the browser. Host-free
/// (Foundation-only) so it is unit-tested — the local host names are injected; the app side only carries
/// out the route (same split as `ShellEscape`).
public enum LinkPolicy {
    /// The schemes safe to hand to the system opener — web + mail only, none that hands off to a local
    /// executable/handler.
    public static let permittedSchemes: Set<String> = ["http", "https", "mailto", "ftp"]

    /// LinkDisposition is the action for a clicked link.
    public enum LinkDisposition: Equatable {
        case open(URL)
        case reveal(URL)
        /// image is a local file with a `imageExtensions` extension, shown as a picture instead of revealed.
        case image(URL)
        /// markdown is a local file with a `markdownExtensions` extension, rendered instead of revealed.
        case markdown(URL)
        /// text is a local file `TextPage` accepts, shown read-only at `line` instead of revealed.
        case text(URL, line: Int?)
        /// document is a local file with a `DocumentPage.extensions` extension, shown as an unprivileged page.
        case document(URL)
        /// pdf is a local file with a `PdfPage.extensions` extension, shown by WebKit's PDF view.
        case pdf(URL)
        case ignore
    }

    /// LinkLocation is a local file a clicked link may name, with the line a `:line[:column]` suffix gave.
    public struct LinkLocation: Equatable, Sendable {
        public let path: String
        public let line: Int?

        public init(path: String, line: Int? = nil) {
            self.path = path
            self.line = line
        }
    }

    /// TextLink is a text page a click opens: the file, the line to mark, the owning session and the panel
    /// size, nil for full size.
    public struct TextLink: Equatable, Sendable {
        public let url: URL
        public let line: Int?
        public let session: UUID
        public let sizePercent: Int?

        public init(url: URL, line: Int?, session: UUID, sizePercent: Int?) {
            self.url = url
            self.line = line
            self.session = session
            self.sizePercent = sizePercent
        }
        /// opensAsLog says whether the click opens a log page following the file: a plain click on a `.log` or `.out`
        /// file, never a `path:line` location, which keeps the static page at that line.
        public var opensAsLog: Bool { line == nil && TextPage.isLog(file: url.path) }
    }

    /// The extensions a clicked local path shows as a picture. SVG is left out: it is a document that can
    /// carry script, not a bitmap.
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]

    /// markdownExtensions lists the local file extensions rendered as Markdown.
    public static let markdownExtensions: Set<String> = ["md", "markdown"]

    /// resolvesLocalhostNames: older macOS leaves `app.localhost` to DNS, where a browser may resolve it itself.
    static let resolvesLocalhostNames: Bool = if #available(macOS 26, *) { true } else { false }

    /// loadsPlainHTTP says whether a web view of this app can load plain http from `host`: an unqualified or
    /// `.local` name, one under `localhost` when `localhostNames`, or a loopback, private or link-local IP literal.
    /// ATS can refuse any other literal, even one reached through a tunnel, so those open in the browser.
    static func loadsPlainHTTP(host: String, localhostNames: Bool = resolvesLocalhostNames) -> Bool {
        // ATS blocks a trailing-dot spelling, so it is matched before the dot is dropped
        if localhostNames, host.lowercased().hasSuffix(".localhost") { return true }
        let host = normalizedHost(host)
        guard !host.isEmpty else { return false }
        if host.hasSuffix(".local") || !host.contains(where: { $0 == "." || $0 == ":" }) { return true }
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            let b = withUnsafeBytes(of: v4) { Array($0) }
            switch (b[0], b[1]) {
            case (127, _), (10, _), (172, 16...31), (192, 168), (169, 254): return true
            default: return false
            }
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, host, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: v6) { Array($0) }
        let loopback = b.dropLast().allSatisfy { $0 == 0 } && b[15] == 1
        return loopback || b[0] & 0xfe == 0xfc || (b[0] == 0xfe && b[1] & 0xc0 == 0x80)
    }

    /// Whether a session web overlay can show `url`: https, or plain http from a host `loadsPlainHTTP`
    /// accepts. `mailto`, `ftp` and other plain http go to the system handler.
    static func overlayCanShow(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return loadsPlainHTTP(host: url.host(percentEncoded: false) ?? "")
        default: return false
        }
    }

    /// Where a clicked link came from. Only a pane and the scratch terminal have an owning session a page
    /// could open on; a HUD link stays in the browser so the click never replaces the HUD it sits in.
    public enum ClickOrigin: Equatable, Sendable {
        case pane(UUID)
        /// remotePane is a pane of a session attached from another Mac, whose printed paths name files there.
        case remotePane(UUID)
        case scratch(UUID)
        case hud
        case programOverlay
        case quick
    }

    /// What a link click should do once the link-open setting is applied. `browser` is the system opener,
    /// whatever handler the scheme maps to.
    public enum Route: Equatable, Sendable {
        case browser(URL)
        case overlay(URL, session: UUID, sizePercent: Int?)
        /// image shows a local picture over `session`, sized from the image; a refused open reveals it instead.
        case image(URL, session: UUID)
        /// markdown renders a local markdown file over `session` at `sizePercent`, nil for full size; a refused
        /// open reveals it instead.
        case markdown(URL, session: UUID, sizePercent: Int?)
        /// text shows a local text file over its session; a refused open reveals it instead.
        case text(TextLink)
        /// document shows a local HTML file over `session` at `sizePercent`, nil for full size; a refused open reveals
        /// it instead.
        case document(URL, session: UUID, sizePercent: Int?)
        /// pdf shows a local PDF file over `session` at `sizePercent`, nil for full size; a refused open reveals it instead.
        case pdf(URL, session: UUID, sizePercent: Int?)
        case reveal(URL)
        /// forwardRemote hands a path clicked in a pane attached from another Mac, as typed, to that Mac, which
        /// resolves and opens it; this Mac never reads or reveals it.
        case forwardRemote(String, session: UUID)
        /// selectSession selects the row a session link names, read in the clicked pane's namespace.
        case selectSession(UUID)
        case ignore

        /// localFile is the file a local route names, which a reveal chord selects in Finder instead; nil for a
        /// web route, a forwarded one, a session link and an ignored link.
        public var localFile: URL? {
            switch self {
            case .image(let url, _), .markdown(let url, _, _), .document(let url, _, _), .pdf(let url, _, _), .reveal(let url): return url
            case .text(let link): return link.url
            case .browser, .overlay, .forwardRemote, .selectSession, .ignore: return nil
            }
        }
    }

    /// Lowercased host names counting as "this machine" for a `file://` link: `localhost` and the
    /// `gethostname()` name (what GNU `ls --hyperlink` emits, e.g. `file://<host>/…`; `eza` uses an empty
    /// host, covered by the empty-host rule). Deliberately NOT `Host.current()`/`ProcessInfo.hostName`:
    /// those resolve via mDNS/Bonjour, tripping the macOS "find devices on local networks" prompt on first
    /// click, while `gethostname()` is a pure syscall. Computed ONCE, the default for `disposition`.
    public static let localHostNames: Set<String> = {
        var raw: Set<String> = ["localhost"]
        var buffer = [CChar](repeating: 0, count: 256)   // gethostname() — the name GNU ls uses, no network
        if gethostname(&buffer, buffer.count) == 0 {
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }   // trim at NUL, then decode
            raw.insert(String(decoding: bytes, as: UTF8.self))
        }
        return expandedHostNames(from: raw)
    }()

    /// Normalize each raw host name and add the `.local`-stripped short form beside the full one. Pure (no
    /// syscalls), so the normalization + `.local` expansion feeding `localHostNames` stays unit-testable.
    static func expandedHostNames(from raw: Set<String>) -> Set<String> {
        var out: Set<String> = []
        for name in raw {
            let norm = normalizedHost(name)
            guard !norm.isEmpty else { continue }
            out.insert(norm)
            if norm.hasSuffix(".local") {
                let short = String(norm.dropLast(6))                               // add the short form too,
                if !short.isEmpty { out.insert(short) }                            // but a bare ".local" → "" is skipped
            }
        }
        return out
    }

    /// Lowercase a host and drop a trailing FQDN dot so matching is stable.
    static func normalizedHost(_ host: String) -> String {
        let lower = host.lowercased()
        return lower.hasSuffix(".") ? String(lower.dropLast()) : lower
    }

    /// The macOS auto-mount roots where a Finder reveal can trigger an NFS/SMB automount: `/net` (`-hosts`),
    /// `/Network` (`/Network/Servers`), `/home` (`auto_home`), PLUS their canonical `/System/Volumes/Data/…`
    /// paths — `/home` is a firmlink/symlink and `auto_home` really lives at `/System/Volumes/Data/home`, so
    /// a LITERAL `/System/Volumes/Data/home/<user>` link would slip past the `/home` entry and still mount.
    /// Matched EXACT or as a `<root>/…` child, case-insensitively (the boot volume is case-insensitive, so
    /// `/NET/…` mounts too), so `/networkx` is NOT caught; the Data root `/System/Volumes/Data` is
    /// deliberately unlisted, backing every real file. The path must already be dot-normalized.
    static func isAutomountPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        return automountRoots.contains { lower == $0 || lower.hasPrefix($0 + "/") }
    }

    // /home is auto_home only on macOS; on Linux it holds every user's files
    private static let automountRoots: [String] = {
        var roots = ["/net", "/network", "/system/volumes/data/home", "/system/volumes/data/net",
                     "/system/volumes/data/network/servers"]
        #if os(macOS)
        roots.append("/home")
        #endif
        return roots
    }()

    /// Collapse `.`/`..` in an ABSOLUTE path with a purely LEXICAL, string-only normalizer — no filesystem
    /// access (unlike `URL.standardizedFileURL`, which stats the target) and no symlink resolution, so the
    /// classifier never touches the automount path it may be about to deny (a `stat` inside autofs could
    /// itself trigger the mount). A leading `..` at the root is dropped; the caller guarantees an absolute
    /// input (`hasPrefix("/")`).
    static func lexicallyNormalizedAbsolutePath(_ path: String) -> String {
        var out: [Substring] = []
        for comp in path.split(separator: "/", omittingEmptySubsequences: true) {
            if comp == "." { continue }
            if comp == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(comp)
        }
        return "/" + out.joined(separator: "/")
    }

    /// disposition maps a raw terminal link to an action: a permitted web/mail scheme → `.open`; a local path → `.image`,
    /// `.markdown`, `.document`, `.pdf`, `.text` or `.reveal` (`localPath`); a `file://` with a non-local host, or any other scheme, schemeless or
    /// unparseable input → `.ignore`. A local path is a LOCAL `file://` link (empty host, or a host in
    /// `localHosts`), host-stripped so Finder never leans on the original authority, or a bare path
    /// (`isBarePath`) taken literally with `~/` expanded against `home`. Both are injected so the decision
    /// stays host-free and unit-testable.
    public static func disposition(for raw: String, localHosts: Set<String> = localHostNames,
                                   home: String = NSHomeDirectory()) -> LinkDisposition {
        if isBarePath(raw) {
            guard !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return .ignore }
            return localPath(raw.hasPrefix("~/") ? home + raw.dropFirst() : raw)
        }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return .ignore }
        if permittedSchemes.contains(scheme) { return .open(url) }
        guard scheme == "file" else { return .ignore }
        let host = normalizedHost(url.host(percentEncoded: false) ?? "")
        guard host.isEmpty || localHosts.contains(host) else { return .ignore }
        return localPath(url.path(percentEncoded: false))
    }

    /// isBarePath says whether `raw` is a path libghostty detected in plain output: never URL-parsed, so
    /// `%`, `#`, `?` and spaces stay part of the name. A relative one arrives resolved when it exists.
    static func isBarePath(_ raw: String) -> Bool {
        raw.hasPrefix("/") || raw.hasPrefix("~/")
    }

    /// localPath classifies a decoded local path: `.image` for an `imageExtensions` file, `.markdown` for a
    /// `markdownExtensions` one, `.document` for a `DocumentPage.extensions` one, `.pdf` for a `PdfPage.extensions` one, `.text` for a `TextPage`-eligible one, `.reveal` for anything else, and `.ignore` for an empty or relative path (which `URL(fileURLWithPath:)` would
    /// resolve against the process directory), a UNC-style `//` path (a remote target the host check cannot
    /// see), or an auto-mount path. The automount check runs after LEXICAL `..` collapsing, so
    /// `/tmp/../net/x` cannot sneak through and the classifier never stats the path it is about to deny.
    /// It never resolves symlinks either: do NOT swap in `standardizedFileURL`/`resolvingSymlinksInPath()`,
    /// which touch the filesystem.
    static func localPath(_ path: String, line: Int? = nil) -> LinkDisposition {
        guard let normalized = guardedLocalPath(path) else { return .ignore }
        let url = URL(fileURLWithPath: normalized, isDirectory: false)
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image(url) }
        if markdownExtensions.contains(ext) { return .markdown(url) }
        if DocumentPage.extensions.contains(ext) { return .document(url) }
        if PdfPage.extensions.contains(ext) { return .pdf(url) }
        return TextPage.isEligible(file: normalized) ? .text(url, line: line) : .reveal(url)
    }

    /// guardedLocalPath is `path` lexically normalized, nil for a relative, UNC-style or auto-mount path, or one
    /// holding a control character: a decoded `%00` would make `open()` read the name before it.
    static func guardedLocalPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let normalized = lexicallyNormalizedAbsolutePath(path)
        return isAutomountPath(normalized) ? nil : normalized
    }

    /// locations lists the files a link may name when only the filesystem can tell which: one ending in
    /// `:line[:column]` or in sentence punctuation (`trimmedSpellings`), the literal path first so a file named
    /// with a colon or a dot still wins, or a relative one joined to the pane's `cwd` before any scheme parse. Empty when `route(for:)` decides the link as typed.
    /// Every candidate passed `guardedLocalPath`, so a refused path is never stat'ed; a remote pane's paths
    /// name files on another Mac and offer none.
    public static func locations(for raw: String, origin: ClickOrigin, cwd: String?,
                                 localHosts: Set<String> = localHostNames, home: String = NSHomeDirectory()) -> [LinkLocation] {
        if case .remotePane = origin { return [] }
        guard !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return [] }
        var relative = false
        let path: String
        if isBarePath(raw) {
            path = raw.hasPrefix("~/") ? home + raw.dropFirst() : raw
        } else if let joined = relativePath(raw, cwd: cwd) {
            (path, relative) = (joined, true)
        } else if let url = URL(string: raw), url.scheme?.lowercased() == "file",
                  case let host = normalizedHost(url.host(percentEncoded: false) ?? ""), host.isEmpty || localHosts.contains(host) {
            path = url.path(percentEncoded: false)
        } else {
            return []
        }
        guard let literal = guardedLocalPath(path) else { return [] }
        let spellings = [literal] + trimmedSpellings(path).compactMap(guardedLocalPath)
        var found: [LinkLocation] = []
        for spelling in spellings {
            let suffix = lineSuffix(spelling)
            if relative || suffix != nil || spellings.count > 1 { found.append(LinkLocation(path: spelling)) }
            if let suffix, let stripped = guardedLocalPath(suffix.path) { found.append(LinkLocation(path: stripped, line: suffix.line)) }
        }
        return found
    }

    /// candidateNames lists the basenames a link clicked in a remote pane may resolve to on its origin, each with the
    /// line that spelling names: a viewer matches a returned snapshot's name against them. Empty for a link naming no file.
    public static func candidateNames(for raw: String) -> [LinkLocation] {
        guard forwardsRemotely(raw) else { return [] }
        let path: String
        if isBarePath(raw) || isRelativeSpelling(raw) {
            path = raw
        } else if let url = URL(string: raw) {
            path = url.path(percentEncoded: false)
        } else {
            return []
        }
        var names: [LinkLocation] = []
        let add = { (spelling: String, line: Int?) in
            let name = String(spelling.reversed().prefix { $0 != "/" }.reversed())
            guard !name.isEmpty, name != ".", name != "..", !names.contains(where: { $0.path == name }) else { return }
            names.append(LinkLocation(path: name, line: line))
        }
        for spelling in [path] + trimmedSpellings(path) {
            add(spelling, nil)
            if let suffix = lineSuffix(spelling) { add(suffix.path, suffix.line) }
        }
        return names
    }

    /// previewBytes is the byte cap of the page a file named `name` opens as, nil for a file no page shows.
    public static func previewBytes(forFileName name: String) -> Int? {
        guard !name.contains("/") else { return nil }
        switch localPath("/" + name) {
        case .image: return ImagePage.maxBytes
        case .markdown: return MarkdownPage.maxBytes
        case .document: return DocumentPage.maxBytes
        case .pdf: return PdfPage.maxBytes
        case .text: return TextPage.maxBytes
        case .open, .reveal, .ignore: return nil
        }
    }

    /// snapshotBytes is the byte cap of a file named `name` copied from another host for an `open` rule.
    static func snapshotBytes(forFileName name: String) -> Int { previewBytes(forFileName: name) ?? saveBytes }

    /// saveBytes is the byte cap of a file copied from another host to be saved, whatever its type.
    static let saveBytes = 64 << 20

    /// isSnapshotName says whether `name`, another host's word, can name a copied file: a plain path component with no
    /// line break or other control character.
    static func isSnapshotName(_ name: String) -> Bool {
        PasteBundle.isSafeComponent(name) && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    /// trailingPunctuation ends a sentence after a printed path; libghostty's path rule keeps it in the link.
    /// A comma or a closing bracket already ends the link, and a detected one never ends in a colon.
    static let trailingPunctuation: Set<Character> = [".", "?", "!", ";"]

    /// trimmedSpellings lists `path` with up to three trailing `trailingPunctuation` characters removed, one at
    /// a time and longest first, so a name really ending in one still wins. It stops before leaving a last
    /// component of punctuation alone, so `/x/..` never becomes `/x/.`. The cap bounds what a click on a long
    /// run builds and stats.
    static func trimmedSpellings(_ path: String) -> [String] {
        var out: [String] = []
        var rest = Substring(path)
        while out.count < 3, let last = rest.last, trailingPunctuation.contains(last) {
            rest = rest.dropLast()
            let name = rest.reversed().prefix { $0 != "/" }
            guard name.contains(where: { !trailingPunctuation.contains($0) }) else { break }
            out.append(String(rest))
        }
        return out
    }

    /// relativePath joins a relative link to an absolute, control-free `cwd`. A first segment with a colon
    /// is a scheme or a host and port, never a directory, so `http://localhost:3000` stays a web link.
    static func relativePath(_ raw: String, cwd: String?) -> String? {
        guard let cwd, cwd.hasPrefix("/"), !cwd.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              isRelativeSpelling(raw) else { return nil }
        return cwd + "/" + raw
    }

    /// isRelativeSpelling says whether `raw` has the shape `relativePath` joins, judged on the text alone.
    static func isRelativeSpelling(_ raw: String) -> Bool {
        guard let slash = raw.firstIndex(of: "/") else { return false }
        let first = raw[..<slash]
        return !first.isEmpty && !first.contains(":") && !first.hasPrefix("~")
    }

    /// forwardsRemotely says whether a link clicked in a remote pane names a file on that pane's Mac: a bare or
    /// relative path, or any `file://` link, whose host only that Mac can judge.
    static func forwardsRemotely(_ raw: String) -> Bool {
        guard !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        if isBarePath(raw) || isRelativeSpelling(raw) { return true }
        return URL(string: raw)?.scheme?.lowercased() == "file"
    }

    /// resolvedLink probes `candidates` in order with `exists` and routes the first found, or `raw` as typed when
    /// none is, with the line the found one names. The caller runs it off the main actor, since `exists` touches the
    /// filesystem.
    public static func resolvedLink(for raw: String, candidates: [LinkLocation], mode: LinkOpenMode, origin: ClickOrigin,
                                    exists: (String) -> Bool) -> (route: Route, line: Int?) {
        guard let found = candidates.first(where: { exists($0.path) }) else {
            return (route(for: raw, mode: mode, origin: origin), nil)
        }
        return (route(for: found, mode: mode, origin: origin), found.line)
    }

    /// resolvedRoute is `resolvedLink`'s route alone.
    public static func resolvedRoute(for raw: String, candidates: [LinkLocation], mode: LinkOpenMode, origin: ClickOrigin,
                                     exists: (String) -> Bool) -> Route {
        resolvedLink(for: raw, candidates: candidates, mode: mode, origin: origin, exists: exists).route
    }

    /// lineSuffix splits a trailing `:line` or `:line:column` off `path`, nil unless the line is 1 or more and a
    /// file name remains. The column is dropped: a text page scrolls to the line.
    static func lineSuffix(_ path: String) -> (path: String, line: Int)? {
        var parts = path.split(separator: ":", omittingEmptySubsequences: false)
        let number = { (part: Substring) -> Int? in
            !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard parts.count >= 2, let last = number(parts[parts.count - 1]) else { return nil }
        var line = last
        if parts.count >= 3, let before = number(parts[parts.count - 2]) {
            line = before
            parts.removeLast()
        }
        parts.removeLast()
        let base = parts.joined(separator: ":")
        guard line >= 1, !base.isEmpty, !base.hasSuffix("/") else { return nil }
        return (base, line)
    }

    /// ClickIntent is what a link click's chord asks for: the setting's route, the browser, or a Finder reveal.
    public enum ClickIntent: Equatable, Sendable {
        case normal, browser, reveal
    }

    /// Both the terminal and native HUD distinguish detected text from explicit destinations.
    /// Markdown links follow the same policy as OSC 8 links. Other actions may have no source.
    public enum ClickSource: Equatable, Sendable {
        case detected, osc8, other
    }

    /// openerFile is the file a user `open` rule may take for a click: a detected link clicked with the plain chord
    /// whose route opens a built-in page. nil leaves the click to its route. agterm-linux calls this one; the variant
    /// taking the click's origin also admits a file no page shows.
    public static func openerFile(for route: Route, source: ClickSource, intent: ClickIntent) -> URL? {
        guard source == .detected, intent == .normal else { return nil }
        switch route {
        case .image(let url, _), .markdown(let url, _, _), .document(let url, _, _), .pdf(let url, _, _): return url
        case .text(let link): return link.url
        case .browser, .overlay, .reveal, .forwardRemote, .selectSession, .ignore: return nil
        }
    }

    /// openerFile is the file a user `open` rule may take for a click from `origin`: any local file a detected link names,
    /// clicked with the plain chord in a pane or the scratch terminal. A HUD, a program overlay and the quick terminal
    /// route every local file to `.reveal`, so the route alone cannot tell their clicks from one on a file no page shows.
    public static func openerFile(for route: Route, origin: ClickOrigin, source: ClickSource, intent: ClickIntent) -> URL? {
        guard source == .detected, intent == .normal else { return nil }
        switch origin {
        case .pane, .scratch: return route.localFile
        case .remotePane, .hud, .programOverlay, .quick: return nil
        }
    }

    /// clickIntent reads a link click's chord. ⌘⇧ asks for the browser over an overlay setting, except under
    /// mouse capture, where ⌘⇧ is the only link click and so follows the setting. ⌘⌥ reveals a local path in
    /// Finder from any origin; under capture, where Shift is the bypass, ⌘⌥⇧ does.
    public static func clickIntent(modifiers: KeyModifiers, mode: LinkOpenMode, origin: ClickOrigin,
                                   mouseCaptured: Bool) -> ClickIntent {
        if modifiers == (mouseCaptured ? [.command, .option, .shift] : [.command, .option]) { return .reveal }
        guard modifiers == [.command, .shift], mode != .browser, !mouseCaptured else { return .normal }
        switch origin {
        case .pane, .remotePane, .scratch: return .browser
        case .hud, .programOverlay, .quick: return .normal
        }
    }

    /// wantsBrowser reports whether a ⌘⇧ link click overrides the overlay setting and goes to the browser.
    public static func wantsBrowser(modifiers: KeyModifiers, mode: LinkOpenMode, origin: ClickOrigin,
                                    mouseCaptured: Bool) -> Bool {
        clickIntent(modifiers: modifiers, mode: mode, origin: origin, mouseCaptured: mouseCaptured) == .browser
    }

    /// Maps a raw link to its route: a session link (`sessionLink`) decides first, then remote forwarding, then
    /// `disposition`. A web link the overlay can show
    /// (`overlayCanShow`), clicked in a pane or the scratch terminal, goes to that session's overlay at the
    /// mode's size when `mode` is an overlay one; an image from there shows over the session in every mode, and a
    /// markdown or HTML file renders there at the mode's size, 95% in browser mode, since a browser would get the raw file.
    /// A remote pane forwards a bare, relative or `file://` path to its Mac (`forwardsRemotely`) and never routes a
    /// local file. Whether the overlay is free right now is the caller's check.
    public static func route(for raw: String, mode: LinkOpenMode, origin: ClickOrigin,
                             localHosts: Set<String> = localHostNames, home: String = NSHomeDirectory()) -> Route {
        if let id = sessionLink(raw) {
            switch origin {
            case .pane, .remotePane, .scratch: return .selectSession(id)
            case .hud, .programOverlay, .quick: return .ignore
            }
        }
        if case .remotePane(let session) = origin, forwardsRemotely(raw) { return .forwardRemote(raw, session: session) }
        return route(disposition(for: raw, localHosts: localHosts, home: home), mode: mode, origin: origin)
    }

    private static let sessionLinkPrefix = "agterm://session/"

    /// sessionLink accepts only the raw session authority and a hyphenated UUID, without URL normalization.
    public static func sessionLink(_ raw: String) -> UUID? {
        guard raw.count == sessionLinkPrefix.count + 36, raw.prefix(sessionLinkPrefix.count).lowercased() == sessionLinkPrefix else { return nil } // 36: a hyphenated UUID
        return UUID(uuidString: String(raw.dropFirst(sessionLinkPrefix.count)))
    }

    /// Maps a location `locations` offered, and the caller found on disk, to its route by the same origin rules.
    public static func route(for location: LinkLocation, mode: LinkOpenMode, origin: ClickOrigin) -> Route {
        route(localPath(location.path, line: location.line), mode: mode, origin: origin)
    }

    private static func route(_ disposition: LinkDisposition, mode: LinkOpenMode, origin: ClickOrigin) -> Route {
        let pageSize = mode == .browser ? 95 : mode.overlaySizePercent
        switch disposition {
        case .ignore: return .ignore
        case .reveal(let url):
            if case .remotePane = origin { return .ignore }
            return .reveal(url)
        case .image(let url):
            switch origin {
            case .pane(let session), .scratch(let session): return .image(url, session: session)
            case .remotePane: return .ignore
            case .hud, .programOverlay, .quick: return .reveal(url)
            }
        case .markdown(let url):
            switch origin {
            case .pane(let session), .scratch(let session):
                return .markdown(url, session: session, sizePercent: pageSize)
            case .remotePane: return .ignore
            case .hud, .programOverlay, .quick: return .reveal(url)
            }
        case .document(let url):
            switch origin {
            case .pane(let session), .scratch(let session):
                return .document(url, session: session, sizePercent: pageSize)
            case .remotePane: return .ignore
            case .hud, .programOverlay, .quick: return .reveal(url)
            }
        case .pdf(let url):
            switch origin {
            case .pane(let session), .scratch(let session):
                return .pdf(url, session: session, sizePercent: pageSize)
            case .remotePane: return .ignore
            case .hud, .programOverlay, .quick: return .reveal(url)
            }
        case .text(let url, let line):
            switch origin {
            case .pane(let session), .scratch(let session):
                return .text(TextLink(url: url, line: line, session: session, sizePercent: pageSize))
            case .remotePane: return .ignore
            case .hud, .programOverlay, .quick: return .reveal(url)
            }
        case .open(let url):
            guard mode != .browser, overlayCanShow(url) else { return .browser(url) }
            switch origin {
            case .pane(let session), .remotePane(let session), .scratch(let session):
                return .overlay(url, session: session, sizePercent: mode.overlaySizePercent)
            case .hud, .programOverlay, .quick: return .browser(url)
            }
        }
    }
}
