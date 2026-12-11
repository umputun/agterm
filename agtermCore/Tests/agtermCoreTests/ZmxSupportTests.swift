import Foundation
import Testing
@testable import agtermCore

struct ZmxSupportTests {
    @Test func paneCommandEndsThePaneWhileCreationCommandReturnsToTheShell() {
        let configuration = ZmxSupport.Configuration(executablePath: "/bundle/zmx", environment: ["SHELL": "/bin/zsh", "ZDOTDIR": "/bundle/zsh"],
                                                     daemonName: "agterm-pane", socketDirectory: "/tmp/zmx", paneID: "pane", sessionHostExecutablePath: "/bundle/host")
        let prefix = ["/bundle/host", "client", "agterm-pane", "--", "/bundle/zmx", "attach", "agterm-pane"]
        let line = "lazygit --path 'two words'"
        let ending = ZmxReplayScript.renderEnding(commandLine: line)
        let returning = ZmxReplayScript.render(commandLine: line, integrationDirectory: "/bundle/zsh", inheritedZdotdir: nil, shell: "/bin/zsh")

        let endingPrefix = ["/bundle/host", "client", "agterm-pane", "--ends-pane", "--", "/bundle/zmx", "attach", "agterm-pane"]
        #expect(ZmxSupport.attachCommand(configuration, replaying: nil, paneCommand: line, denylist: []) ==
                CommandRestore.shellQuotedLine(endingPrefix + ["/bin/zsh", "-lic", ending]))
        #expect(ZmxSupport.attachCommand(configuration, replaying: nil, creationCommand: line, denylist: []) ==
                CommandRestore.shellQuotedLine(prefix + ["/bin/zsh", "-lic", returning]))
    }

    @Test func configurationUsesPasswordDatabaseZshAndFullPaneIdentity() throws {
        let resources = try makeResources(withLoader: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let paneID = UUID(uuidString: "ABCDEF01-2345-6789-ABCD-EF0123456789")!

        let result = ZmxSupport.configuration(for: .init(
            zmxExecutablePath: "/bin/echo",
            passwordDatabaseShell: "/bin/zsh",
            resourcesDirectory: resources.path,
            stateDirectory: "/tmp/agterm-state",
            paneIdentity: paneID,
            baseEnvironment: ["AGTERM_ENABLED": "1", "AGTERM_PANE_ID": "old"],
            inheritedZdotdir: "/Users/test/.config/zsh"
        ))
        let configuration = try #require(result.value)

        #expect(configuration.daemonName == "agterm-abcdef0123456789abcdef0123456789")
        #expect(configuration.paneID == paneID.uuidString)
        #expect(configuration.command == "'/bin/echo' 'attach' 'agterm-abcdef0123456789abcdef0123456789'")
        #expect(configuration.environment["AGTERM_ENABLED"] == "1")
        #expect(configuration.environment["AGTERM_PANE_ID"] == paneID.uuidString)
        #expect(configuration.environment["SHELL"] == "/bin/zsh")
        #expect(configuration.environment["ZDOTDIR"] == resources.path + "/shell-integration/zsh")
        #expect(configuration.environment["GHOSTTY_ZSH_ZDOTDIR"] == "/Users/test/.config/zsh")
        #expect(configuration.environment["ZMX_DIR"] == configuration.socketDirectory)
        #expect(configuration.environment["ZMX_NO_DETACH_KEY"] == "1")
    }

    @Test func leadAttachmentReachesTheAttachEnvironmentAndAnInheritedOneDoesNot() throws {
        let resources = try makeResources(withLoader: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let inherited = ["ZMX_MANAGED": "stale", "ZMX_MANAGED_CLAIM": "1"]
        func environment(lead: ZmxLeadAttachment?) throws -> [String: String] {
            let inputs = ZmxSupport.Inputs(zmxExecutablePath: "/bin/echo", passwordDatabaseShell: "/bin/zsh",
                                          resourcesDirectory: resources.path, stateDirectory: "/tmp/agterm-state",
                                          paneIdentity: UUID(), baseEnvironment: inherited, inheritedZdotdir: nil,
                                          lead: lead)
            return try #require(ZmxSupport.configuration(for: inputs).value).environment
        }

        let unmanaged = try environment(lead: nil)
        #expect(unmanaged["ZMX_MANAGED"] == nil)
        #expect(unmanaged["ZMX_MANAGED_CLAIM"] == nil)

        let recovering = try environment(lead: ZmxLeadAttachment(nonce: "n1", claim: false))
        #expect(recovering["ZMX_MANAGED"] == "n1")
        #expect(recovering["ZMX_MANAGED_CLAIM"] == nil)

        let claiming = try environment(lead: ZmxLeadAttachment(nonce: "n2", claim: true))
        #expect(claiming["ZMX_MANAGED"] == "n2")
        #expect(claiming["ZMX_MANAGED_CLAIM"] == "1")
    }

    @Test(arguments: [false, true])
    func fishAttachMergesTheIntegrationRootIntoTheLaunchEnvironment(withSessionHost: Bool) throws {
        let resources = try makeFishResources(withMarker: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let root = resources.path + "/shell-integration"
        let recorder = resources.appending(path: "record-xdg")
        try "#!/bin/sh\nprintf '%s' \"$XDG_DATA_DIRS\" > \"$RESULT_FILE\"\n".writeExecutable(to: recorder, mode: 0o700)
        let cases: [(inherited: String?, pane: String?, expected: String)] = [
            ("/custom/share", nil, root + ":/custom/share"),
            (nil, nil, root + ":/usr/local/share:/usr/share"),
            ("", nil, root + ":/usr/local/share:/usr/share"),
            ("/custom/share", "/pane/share", root + ":/pane/share"),
            (root, nil, root),
            (root + ":/first:" + root + "::/second:" + root, nil, root + ":/first:/second"),
            ("/with space:/with'quote:/with\\backslash:/glob/*:", nil,
             root + ":/with space:/with'quote:/with\\backslash:/glob/*"),
        ]

        for (inherited, pane, expected) in cases {
            let configuration = try #require(ZmxSupport.configuration(for: .init(
                zmxExecutablePath: recorder.path, passwordDatabaseShell: "/bin/fish",
                resourcesDirectory: resources.path, stateDirectory: "/tmp/agterm-state", paneIdentity: UUID(),
                baseEnvironment: pane.map { ["XDG_DATA_DIRS": $0] } ?? [:], inheritedZdotdir: nil,
                sessionHostExecutablePath: withSessionHost ? recorder.path : nil
            )).value)
            let result = resources.appending(path: "result-\(UUID().uuidString)")
            var environment = ProcessInfo.processInfo.environment
            environment["XDG_DATA_DIRS"] = inherited
            environment.merge(configuration.environment) { _, surface in surface }
            environment["RESULT_FILE"] = result.path
            let line = ZmxSupport.attachCommand(configuration, replaying: nil, denylist: [])
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["--noprofile", "--norc", "-c", "exec -l " + line]
            process.environment = environment
            try process.run()
            process.waitUntilExit()

            #expect(process.terminationStatus == 0)
            #expect(try String(contentsOf: result, encoding: .utf8) == expected)
        }
    }

    @Test func configurationClearsInheritedZmxSessionContext() throws {
        let resources = try makeResources(withLoader: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        let inputs = makeInputs(resources: resources, baseEnvironment: [
            "AGTERM_ENABLED": "1",
            "ZMX_SESSION": "parent-session",
            "ZMX_SESSION_PREFIX": "parent.",
        ])

        let configuration = try #require(ZmxSupport.configuration(for: inputs).value)

        #expect(configuration.environment["AGTERM_ENABLED"] == "1")
        #expect(configuration.environment["ZMX_SESSION"] == "")
        #expect(configuration.environment["ZMX_SESSION_PREFIX"] == "")
    }

    // another path here leaves every shell an older build started running where no update can find it
    @Test func aStatePathKeepsTheSocketDirectoryOlderBuildsUsed() {
        #expect(ZmxSupport.socketDirectory(forStateDirectory: "/agterm-no-such/state") == "/tmp/agterm-zmx-1ce466ee6f275a16")
    }

    @Test func canonicalStatePathsShareNamespace() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "agterm-zmx-state-\(UUID().uuidString)")
        let real = root.appending(path: "real")
        let link = root.appending(path: "link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ZmxSupport.socketDirectory(forStateDirectory: real.path) ==
                ZmxSupport.socketDirectory(forStateDirectory: link.path))
    }

    @Test(arguments: [
        (["tmux"], Set(["tmux"])),
        (["echo", "a\u{0A}b"], Set<String>()),
        (["grep", "caf\u{FFFD}"], Set<String>()),
        ([""], Set<String>()),
    ])
    func refusedReplayKeepsTheBareAttach(argv: [String], denylist: Set<String>) {
        let configuration = replayConfiguration()

        #expect(ZmxSupport.attachCommand(
            configuration, replaying: argv, creationCommand: "echo durable", denylist: denylist
        ) ==
                configuration.command)
    }

    private func makeInputs(resources: URL, shell: String = "/bin/zsh",
                            baseEnvironment: [String: String] = [:]) -> ZmxSupport.Inputs {
        .init(zmxExecutablePath: "/bin/echo", passwordDatabaseShell: shell,
              resourcesDirectory: resources.path, stateDirectory: "/tmp/agterm-state",
              paneIdentity: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
              baseEnvironment: baseEnvironment, inheritedZdotdir: nil)
    }

    private func replayConfiguration() -> ZmxSupport.Configuration {
        .init(
            executablePath: "/bin/zmx",
            environment: [
                "SHELL": "/bin/zsh",
                "ZDOTDIR": "/bundle resources/zsh",
                "GHOSTTY_ZSH_ZDOTDIR": "/user/zsh",
            ],
            daemonName: "agterm-pane", socketDirectory: "/tmp/zmx", paneID: "pane"
        )
    }

    private func makeResources(withLoader: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "agterm-zmx-resources-\(UUID().uuidString)")
        let integration = root.appending(path: "shell-integration/zsh")
        try FileManager.default.createDirectory(at: integration, withIntermediateDirectories: true)
        if withLoader {
            try Data().write(to: integration.appending(path: ".zshenv"))
        }
        return root
    }

    private func makeFishResources(withMarker: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "agterm-zmx-fish-resources-\(UUID().uuidString)")
        let integration = root.appending(path: "shell-integration")
        try FileManager.default.createDirectory(at: integration, withIntermediateDirectories: true)
        if withMarker {
            let marker = integration.appending(path: "fish/vendor_conf.d/ghostty-shell-integration.fish")
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: marker)
        }
        return root
    }
}

private extension Result {
    var value: Success? {
        guard case let .success(value) = self else { return nil }
        return value
    }

    var failure: Failure? {
        guard case let .failure(error) = self else { return nil }
        return error
    }
}
