import agtermCore
import XCTest
@testable import agterm

/// AppKit parks an accessory view narrower than the alert at the window's left margin, under the icon, so
/// the option checkboxes need an explicit indent to line up with the text they belong to.
@MainActor
final class WelcomeAlertTests: XCTestCase {
    func testCombinedInstallationProbesOnceAndFinishesSkillBeforeHooks() async {
        let captured = OpenCodeEnvironmentProbe.Result(version: .v2, v2ConfigurationDirectory: "/opencode", codexHome: "/custom/codex",
                                                      copilotHome: nil)
        var events: [String] = []
        await AgentInstallers.run(skill: true, hooks: true, probe: {
            events.append("probe")
            await Task.yield()
            return captured
        }, installSkill: { result in
            XCTAssertEqual(result?.codexHome, captured.codexHome)
            events.append("skill result dismissed")
        }, installHooks: { result in
            XCTAssertEqual(result?.codexHome, captured.codexHome)
            XCTAssertEqual(result?.v2ConfigurationDirectory, captured.v2ConfigurationDirectory)
            XCTAssertEqual(events.last, "skill result dismissed")
            events.append("hooks result dismissed")
        })
        XCTAssertEqual(events, ["probe", "skill result dismissed", "hooks result dismissed"])
    }

    private func firstTextField(in view: NSView, matching value: String) -> NSTextField? {
        for subview in view.subviews {
            if let field = subview as? NSTextField, field.stringValue == value { return field }
            if let found = firstTextField(in: subview, matching: value) { return found }
        }
        return nil
    }
}
