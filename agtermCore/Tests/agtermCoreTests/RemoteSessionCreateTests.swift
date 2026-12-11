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
}

private extension Result where Failure == ArgumentRejection {
    var failureMessage: String? {
        if case .failure(let rejection) = self { return rejection.message }
        return nil
    }
}
