import Foundation
import Testing
@testable import agtermCore

struct LinkPolicyTests {
    // MARK: disposition (open / reveal / ignore)

    /// A fixed injected set so host matching is deterministic in tests (independent of the real machine).
    static let localHosts: Set<String> = ["myhost", "localhost"]

    /// A local `file://` reveals the HOST-STRIPPED, dot-normalized path — Finder never sees the original
    /// authority — so every host form of `/tmp/x.bin` resolves to the same plain `file:///tmp/x.bin`.
    @Test(arguments: [
        ("file:///tmp/x.bin", "file:///tmp/x.bin"),            // empty host
        ("file:/tmp/x.bin", "file:///tmp/x.bin"),              // authority-less (single-slash) form → no host
        ("file://localhost/tmp/x.bin", "file:///tmp/x.bin"),   // localhost — host stripped
        ("file://myhost/tmp/x.bin", "file:///tmp/x.bin"),      // this machine's own name (GNU ls) — host stripped
        ("file://MYHOST/tmp/x.bin", "file:///tmp/x.bin"),      // host match is case-insensitive
        ("file://myhost./tmp/x.bin", "file:///tmp/x.bin"),     // trailing FQDN dot is stripped
        ("FILE:///tmp/x.bin", "file:///tmp/x.bin"),            // scheme match is case-insensitive
        ("file:///tmp/../tmp/x.bin", "file:///tmp/x.bin"),     // dot segments normalized away
        ("file://myhost/tmp/a%20b.bin", "file:///tmp/a%20b.bin"),  // percent-encoded space survives the round-trip
        ("file:///Applications/Some.app", "file:///Applications/Some.app"),  // revealed in Finder, NOT launched
    ])
    func localFileReveals(_ raw: String, _ expected: String) {
        guard case let .reveal(url) = LinkPolicy.disposition(for: raw, localHosts: Self.localHosts) else {
            Issue.record("expected .reveal for \(raw)"); return
        }
        #expect(url.absoluteString == expected)
    }

    @Test(arguments: [
        "file:///net/server/share/x.bin",         // /net (-hosts) auto-mount root
        "file:///Network/Servers/host/share",     // /Network auto-mount root
        "file://localhost/net/server/share",      // local host but an auto-mount path
        "file:///tmp/../net/server/share",        // dot segments resolve INTO /net — must still ignore
        "file:///tmp/%2E%2E/net/server/share",    // percent-encoded `..` decodes BEFORE normalization — still ignore
        "file:///NET/server/share",               // auto-mount match is case-insensitive
        "file:///net",                            // bare root (no child) — exercises the `lower == root` branch
        "file:///network",                        // bare root
        "file:///System/Volumes/Data/home/someone/x.bin",     // canonical Data path where auto_home really mounts
        "file:///System/Volumes/Data/net/server/share",      // canonical Data /net
        "file:///System/Volumes/Data/Network/Servers/host",  // canonical Data /Network/Servers
    ])
    func autoMountPathsIgnored(_ raw: String) {
        #expect(LinkPolicy.disposition(for: raw, localHosts: Self.localHosts) == .ignore)
    }

    @Test(arguments: [
        "file://otherhost/tmp/x.txt",             // non-local host → ignore (would trip a Finder network mount)
        "file://remote.example.com/share/x.txt",
    ])
    func nonLocalFileIgnored(_ raw: String) {
        #expect(LinkPolicy.disposition(for: raw, localHosts: Self.localHosts) == .ignore)
    }

    // a decoded NUL made open() read the name before it while eligibility judged the suffix after it
    @Test(arguments: ["file:///tmp/id_rsa%00.go", "file:///tmp/id_rsa%00.md", "file://localhost/tmp/a%0A.txt",
                      "file:///tmp/a%00.go:3"])
    func aFileLinkDecodingToAControlCharacterIsIgnoredAndOffersNothing(_ raw: String) {
        #expect(LinkPolicy.disposition(for: raw, localHosts: Self.localHosts) == .ignore)
        #expect(LinkPolicy.locations(for: raw, origin: .pane(Self.session), cwd: "/w", localHosts: Self.localHosts).isEmpty)
    }

    @Test(arguments: [
        "javascript:alert(1)",
        "vscode://file/x",
        "tel:+15550100",
        "example.com",
        "",
        "   ",
    ])
    func otherSchemesIgnore(_ raw: String) {
        #expect(LinkPolicy.disposition(for: raw, localHosts: Self.localHosts) == .ignore)
    }

    @Test(arguments: [
        "file:////server/share/x.txt",          // empty host, UNC-style path — remote target hidden in the path
        "file://localhost//server/share/x.txt",  // local host but UNC path — still a network target
        "file://localhost/%2Fserver/share",     // encoded slash decodes to a leading // — still a UNC target
    ])
    func uncPathsIgnored(_ raw: String) {
        #expect(LinkPolicy.disposition(for: raw, localHosts: Self.localHosts) == .ignore)
    }

    // MARK: bare paths and images

    static let home = "/Users/me"

    @Test(arguments: [
        "//server/share/x.png",
        "/net/host/x.png",
        "/tmp/../net/x.png",
        "~",
        "~user/x.png",
        "src/x.png",
        "./x.png",
        "/tmp/x.png\u{00}/etc/other",
        "/tmp/x\ny.png",
    ])
    func unsafeOrRelativeBarePathsIgnored(_ raw: String) {
        #expect(LinkPolicy.disposition(for: raw, localHosts: Self.localHosts, home: Self.home) == .ignore)
    }

    // regression: a pane attached from another Mac revealed this Mac's same-named file for a local-host file:// link
    @Test(arguments: ["/tmp/shot.png", "~/notes.txt", "/tmp/notes.md", "/tmp/pr.html", "/tmp/x.bin", "./report.html",
                      "src/main.py:42", "file:///tmp/shot.png", "file://localhost/tmp/notes.md", "file://myhost/tmp/pr.html",
                      "file://buildbox/tmp/a.go", "file:///tmp/x.bin"])
    func remotePaneForwardsEveryFilePathAsTyped(_ raw: String) {
        let route = LinkPolicy.route(for: raw, mode: .overlay, origin: .remotePane(Self.session), localHosts: Self.localHosts,
                                     home: Self.home)
        #expect(route == .forwardRemote(raw, session: Self.session))
        #expect(route.localFile == nil)
    }

    // MARK: route (browser / overlay / reveal / ignore)

    static let session = UUID()

    // MARK: text pages and line locations

    private static func loc(_ path: String, _ line: Int? = nil) -> LinkPolicy.LinkLocation {
        LinkPolicy.LinkLocation(path: path, line: line)
    }

    private static func locations(_ raw: String, cwd: String? = nil,
                                  origin: LinkPolicy.ClickOrigin = .pane(session)) -> [LinkPolicy.LinkLocation] {
        LinkPolicy.locations(for: raw, origin: origin, cwd: cwd, localHosts: localHosts, home: home)
    }

    // regression: a path printed at the end of a sentence kept the period and never opened
    @Test func sentencePunctuationAfterAPathNamesTheLiteralThenEachShorterSpelling() {
        #expect(Self.locations("/tmp/review.md.") == [Self.loc("/tmp/review.md."), Self.loc("/tmp/review.md")])
        #expect(Self.locations("/tmp/a.md?") == [Self.loc("/tmp/a.md?"), Self.loc("/tmp/a.md")])
        #expect(Self.locations("/tmp/a.md;") == [Self.loc("/tmp/a.md;"), Self.loc("/tmp/a.md")])
        #expect(Self.locations("/tmp/a.md?!") == [Self.loc("/tmp/a.md?!"), Self.loc("/tmp/a.md?"), Self.loc("/tmp/a.md")])
        #expect(Self.locations("~/a.md.") == [Self.loc(Self.home + "/a.md."), Self.loc(Self.home + "/a.md")])
        #expect(Self.locations("src/a.md.", cwd: "/w") == [Self.loc("/w/src/a.md."), Self.loc("/w/src/a.md")])
        #expect(Self.locations("file:///tmp/a.md.") == [Self.loc("/tmp/a.md."), Self.loc("/tmp/a.md")])
    }

    @Test(arguments: ["/net.", "/net/host/a.md.", "/Network.", "//host/share/a.md.", "/tmp/../net/a.md."])
    func aTrimmedSpellingInsideARefusedRootIsNeverOffered(_ raw: String) {
        #expect(!Self.locations(raw).contains { LinkPolicy.isAutomountPath($0.path) || $0.path.hasPrefix("//") })
    }

    @Test(arguments: ["/net/x/a.go:3", "/Network/a.go:3", "/tmp/../net/x/a.go:3",
                      "//host/share/a.go:3", "/System/Volumes/Data/home/me/a.go:3"])
    func refusedAbsolutePathsOfferNothingToStat(_ raw: String) {
        #expect(Self.locations(raw, cwd: "/w").isEmpty)
    }

    @Test(arguments: [("./notes.md:12", ["/w/notes.md"], 12),
                      ("./a.go:42", ["/w/a.go", "/w/a.go:42"], nil)] as [(String, Set<String>, Int?)])
    func aClickNamesItsLineUnlessAFileIsSpelledThatWay(_ raw: String, _ files: Set<String>, _ line: Int?) {
        let resolved = LinkPolicy.resolvedLink(for: raw, candidates: Self.locations(raw, cwd: "/w"), mode: .overlay,
                                               origin: .pane(Self.session)) { files.contains($0) }
        #expect(resolved.line == line)
        #expect(resolved.route.localFile != nil)
    }

    #if os(macOS)

    #else
    // regression: the macOS auto_home root refused every Linux user's files, so a click in agterm-server's panes opened nothing
    @Test func aHomePathIsAnOrdinaryFileOnLinux() {
        #expect(Self.locations("./notes.md:3", cwd: "/home/agterm").contains { $0.path == "/home/agterm/notes.md" })
        #expect(LinkPolicy.disposition(for: "file:///home/agterm/x.bin", localHosts: Self.localHosts)
            == .reveal(URL(fileURLWithPath: "/home/agterm/x.bin", isDirectory: false)))
    }
    #endif

    // MARK: click intent

    @Test func openerFileTakesOnlyAPlainClickOnADetectedLinkToAPreviewRoute() {
        let file = URL(fileURLWithPath: "/tmp/a.md", isDirectory: false)
        let session = UUID()
        let previews: [LinkPolicy.Route] = [
            .image(file, session: session), .markdown(file, session: session, sizePercent: nil),
            .document(file, session: session, sizePercent: 95), .pdf(file, session: session, sizePercent: 95),
            .text(LinkPolicy.TextLink(url: file, line: 3, session: session, sizePercent: nil)),
        ]
        for route in previews {
            #expect(LinkPolicy.openerFile(for: route, source: .detected, intent: .normal) == file)
            for source in [LinkPolicy.ClickSource.osc8, .other] {
                #expect(LinkPolicy.openerFile(for: route, source: source, intent: .normal) == nil)
            }
            for intent in [LinkPolicy.ClickIntent.browser, .reveal] {
                #expect(LinkPolicy.openerFile(for: route, source: .detected, intent: intent) == nil)
            }
        }
        let others: [LinkPolicy.Route] = [
            .reveal(file), .browser(URL(string: "https://example.com")!),
            .overlay(URL(string: "https://example.com")!, session: session, sizePercent: nil),
            .forwardRemote("/tmp/a.md", session: session), .selectSession(session), .ignore,
        ]
        for route in others {
            #expect(LinkPolicy.openerFile(for: route, source: .detected, intent: .normal) == nil)
        }
        let opened = { (route: LinkPolicy.Route, origin: LinkPolicy.ClickOrigin) in
            LinkPolicy.openerFile(for: route, origin: origin, source: .detected, intent: .normal)
        }
        for route in previews + [.reveal(file)] {
            for origin in [LinkPolicy.ClickOrigin.pane(session), .scratch(session)] { #expect(opened(route, origin) == file) }
            for origin in [LinkPolicy.ClickOrigin.remotePane(session), .hud, .programOverlay, .quick] {
                #expect(opened(route, origin) == nil)
            }
        }
        #expect(LinkPolicy.openerFile(for: .reveal(file), origin: .pane(session), source: .osc8, intent: .normal) == nil)
        #expect(LinkPolicy.openerFile(for: .reveal(file), origin: .pane(session), source: .detected, intent: .reveal) == nil)
        for route in others.dropFirst() { #expect(opened(route, .pane(session)) == nil) }
    }
}
