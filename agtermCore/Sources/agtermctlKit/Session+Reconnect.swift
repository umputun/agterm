import ArgumentParser
import agtermCore

extension Session {
    struct Reconnect: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Start an attached session's stream to its origin when it is down, including one paused by an SSH agent refusal.")
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionReconnect, target: target.target, args: options.withWindow())
        }
    }
}
