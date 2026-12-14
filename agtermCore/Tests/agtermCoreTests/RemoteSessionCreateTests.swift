import Foundation
import Testing
@testable import agtermCore

@MainActor
struct RemoteSessionCreateTests {
    private func args(host: String? = "buildbox", originWindow: String? = nil) -> ControlArgs {
        var args = ControlArgs(host: host)
        args.originWindow = originWindow
        return args
    }

    // a bare `--cwd=` reached the origin as a missing value, and its CLI exited 64
    @Test func argumentsKeepAnEmptyValueAsItsOwnWordAndJoinADashLeadingOne() {
        let empty = RemoteSessionCreate(host: "srv", cwd: "", command: "")
        let dashed = RemoteSessionCreate(host: "srv", cwd: "-dir", command: "-v")

        #expect(empty.arguments(origin: .server, workspaceName: "dev")
            == ["session", "new", "--workspace-name=dev", "--create-workspace", "--no-select", "--cwd", "", "--command", ""])
        #expect(dashed.arguments(origin: .server, workspaceName: "dev")
            == ["session", "new", "--workspace-name=dev", "--create-workspace", "--no-select", "--cwd=-dir", "--command=-v"])
    }

    @Test func anExistingWorkspaceIsNamedByIdAndNeverCreated() {
        let create = RemoteSessionCreate(host: "srv", cwd: "/w", workspace: "root")

        #expect(create.arguments(origin: .mac(window: "W1"), workspaceName: "dev")
            == ["session", "new", "--window=W1", "--workspace=root", "--no-select", "--cwd=/w"])
    }
}
