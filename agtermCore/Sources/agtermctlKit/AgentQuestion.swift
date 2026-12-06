import ArgumentParser
import Foundation
import agtermCore

/// AgentQuestionCall is Claude Code's AskUserQuestion call as its PreToolUse hook receives it.
struct AgentQuestionCall {
    struct Option: Equatable {
        let label: String
        let description: String?
    }

    struct Question: Equatable {
        let text: String
        let header: String
        let options: [Option]
        let multiple: Bool
    }

    static let maxQuestions = 4

    let questions: [Question]
    /// transcript is where the call's turn is recorded, nil when the payload does not name the file, call and prompt.
    let transcript: AgentTranscript.Anchor?
    /// context is an excerpt of the text Claude wrote in the call's turn, sent with each question.
    var context: String?
    private let input: [String: Any]

    /// Nil for another tool, a subagent's call, and a call the asks cannot carry whole.
    init?(payload: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["hook_event_name"] as? String == "PreToolUse", object["tool_name"] as? String == "AskUserQuestion",
              (object["agent_id"] as? String ?? "").isEmpty,
              let input = object["tool_input"] as? [String: Any], let raw = input["questions"] as? [[String: Any]],
              (1...Self.maxQuestions).contains(raw.count) else { return nil }
        let parsed = raw.compactMap(Self.question)
        guard parsed.count == raw.count, Set(parsed.map(\.text)).count == parsed.count else { return nil }
        questions = parsed
        self.input = input
        if let path = object["transcript_path"] as? String, let call = object["tool_use_id"] as? String,
           let prompt = object["prompt_id"] as? String {
            transcript = AgentTranscript.Anchor(path: path, toolUseID: call, promptID: prompt)
        } else {
            transcript = nil
        }
    }

    private static func question(_ raw: [String: Any]) -> Question? {
        guard let text = raw["question"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !hasControls(text),
              let rawOptions = raw["options"] as? [[String: Any]],
              (1...ControlAskChoice.maxChoices).contains(rawOptions.count) else { return nil }
        let header = raw["header"] as? String ?? ""
        let multiple = raw["multiSelect"] as? Bool ?? false
        let options = rawOptions.compactMap { option($0, multiple: multiple) }
        guard options.count == rawOptions.count, !hasControls(header, allowing: "\n") else { return nil }
        return Question(text: text, header: header, options: options, multiple: multiple)
    }

    private static func option(_ raw: [String: Any], multiple: Bool) -> Option? {
        guard raw["preview"] == nil || raw["preview"] is NSNull,
              let label = raw["label"] as? String, !label.isEmpty, !hasControls(label) else { return nil }
        // the answer joins the ticked labels with ", ", so a label holding one could not be told apart
        if multiple, label.contains(", ") { return nil }
        let description = raw["description"] as? String ?? ""
        guard !hasControls(description, allowing: "\n") else { return nil }
        return Option(label: label, description: description.isEmpty ? nil : description)
    }

    private static func hasControls(_ text: String, allowing allowed: Unicode.Scalar? = nil) -> Bool {
        text.unicodeScalars.contains { ($0.value < 0x20 || $0.value == 0x7f) && $0 != allowed }
    }

    /// decision is the hook output that answers the call.
    func decision(answers: [String]) throws -> String {
        var updated = input
        updated["answers"] = Dictionary(uniqueKeysWithValues: zip(questions.map(\.text), answers))
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "allow",
                                                            "updatedInput": updated]]
        return String(decoding: try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]), as: UTF8.self)
    }
}

/// AgentQuestionRunner puts a call's questions to the phone showing the pane, one ask at a time.
final class AgentQuestionRunner: @unchecked Sendable {
    struct Place {
        let session: String
        let paneID: String
    }

    /// deadlineSeconds bounds the whole exchange, the review included; the hook's own timeout is longer.
    static let deadlineSeconds: TimeInterval = 3500
    static let nextID = "next", sendID = "send", declineID = "agent"

    struct Environment {
        var send: (ControlRequest) throws -> SocketReply
        var now: () -> Date = Date.init
        var parent: () -> Int32 = { getppid() }
        /// pause waits up to the given seconds, less when stopped.
        var pause: ((TimeInterval) -> Void)?
    }

    private struct Abstained: Error {}

    private let call: AgentQuestionCall
    private let place: Place
    private let environment: Environment
    private let started: Date
    private let launcher: Int32
    private let wake = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stopping = false
    private var token: String?

    init(call: AgentQuestionCall, place: Place, environment: Environment) {
        self.call = call
        self.place = place
        self.environment = environment
        started = environment.now()
        launcher = environment.parent()
    }

    /// stop makes `run` cancel what it has open and abstain. Safe from any thread.
    func stop() {
        lock.lock()
        stopping = true
        lock.unlock()
        wake.signal()
    }

    /// run returns the hook output, nil when Claude should ask its question itself.
    func run() -> String? {
        do {
            // the host checks each ask again; judging them all first keeps a later one from being refused half way
            let steps = call.questions.indices.map { question($0) }
            guard steps.allSatisfy(Self.fits) else { return nil }
            var answers: [String] = []
            for (index, step) in steps.enumerated() {
                answers.append(try answer(step, to: call.questions[index]))
            }
            if answers.count > 1 { _ = try ask(review(answers)) }
            return try call.decision(answers: answers)
        } catch {
            return nil
        }
    }

    // MARK: asks

    private func question(_ index: Int) -> ControlArgs {
        let question = call.questions[index], several = call.questions.count > 1
        var args = arguments(title: question.text, message: several ? "Claude Code · \(index + 1) of \(call.questions.count)" : "Claude Code",
                             button: several ? ControlAskButton(id: Self.nextID, label: "Next") : ControlAskButton(id: Self.sendID, label: "Send"))
        args.choices = question.options.enumerated().map { ControlAskChoice(id: String($0.offset), label: $0.element.label, subtitle: $0.element.description) }
        args.multiple = question.multiple ? true : nil
        args.other = "Other"
        return args
    }

    private func review(_ answers: [String]) -> ControlArgs {
        let lines = zip(call.questions, answers).map { question, answer in
            "\(Self.oneLine(question.header.isEmpty ? question.text : question.header)): \(Self.oneLine(answer))"
        }
        return arguments(title: answers.count == 2 ? "Send both answers?" : "Send all \(answers.count) answers?",
                         message: lines.joined(separator: "\n"), button: ControlAskButton(id: Self.sendID, label: "Send"))
    }

    private func arguments(title: String, message: String, button: ControlAskButton) -> ControlArgs {
        var args = ControlArgs(message: message, buttons: [ControlAskButton(id: Self.declineID, label: "In Claude"), button],
                               defaultButton: button.id, title: title)
        args.paneID = place.paneID
        args.cancelButton = Self.declineID
        args.context = call.context
        return args
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private static func fits(_ args: ControlArgs) -> Bool {
        let form = AskChoiceForm(choices: args.choices ?? [], multiple: args.multiple == true, other: args.other)
        let ask = PendingAsk(id: UUID().uuidString, title: args.title ?? "", message: args.message, buttons: args.buttons ?? [],
                             defaultID: args.defaultButton, form: .choices(form), cancelID: args.cancelButton)
        return PresentationAsk(ask, pane: .identity(UUID()), owner: .max, offer: .max).fitsFrames()
    }

    /// answer asks one step, again with the reason when a checkbox question comes back with nothing picked or typed:
    /// Claude takes an empty answer as no answer, which would send it and the answers already given back to Claude.
    private func answer(_ step: ControlArgs, to question: AgentQuestionCall.Question) throws -> String {
        var asked = step
        while true {
            let result = try ask(asked)
            guard question.multiple, (result.selected ?? []).isEmpty, (result.text ?? "").isEmpty else {
                return try Self.answer(result, to: question)
            }
            asked.message = (step.message ?? "") + "\nPick at least one, or choose In Claude."
        }
    }

    private static func answer(_ result: ControlAskResult, to question: AgentQuestionCall.Question) throws -> String {
        let picked = (result.selected ?? []).compactMap(Int.init)
        guard picked.allSatisfy(question.options.indices.contains) else { throw Abstained() }
        let values = picked.map { question.options[$0].label } + [result.text].compactMap { $0 }
        guard !values.isEmpty, question.multiple || values.count == 1 else { throw Abstained() }
        return values.joined(separator: ", ")
    }

    private var remaining: TimeInterval { Self.deadlineSeconds - environment.now().timeIntervalSince(started) }

    private var stopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopping
    }

    private func checkGoing() throws {
        guard !stopped, remaining > 0, environment.parent() == launcher else { throw Abstained() }
    }

    private func ask(_ step: ControlArgs) throws -> ControlAskResult {
        try checkGoing()
        var args = step
        args.timeout = remaining
        args.token = token
        let opened = try environment.send(ControlRequest(cmd: .askAgent, target: place.session, args: args))
        guard opened.response.ok, let id = opened.response.result?.id else { throw Abstained() }
        do {
            guard let lead = opened.response.result?.token else { throw Abstained() }
            if token == nil { _ = try? environment.send(blocked) }
            token = lead
            return try waitForAnswer(id)
        } catch {
            _ = try? environment.send(ControlRequest(cmd: .askCancel, target: id))
            throw error
        }
    }

    // no status hook runs while this one holds, so the session would go on reading active
    private var blocked: ControlRequest {
        ControlRequest(cmd: .sessionStatus, target: place.session, args: ControlArgs(paneID: place.paneID, status: "blocked"))
    }

    private func waitForAnswer(_ id: String) throws -> ControlAskResult {
        var pending = 0
        while true {
            try checkGoing()
            let polled = try environment.send(ControlRequest(cmd: .askResult, target: id))
            guard polled.response.ok, let result = polled.response.result?.ask else { throw Abstained() }
            switch result.result {
            case .answered: return result
            case .pending:
                pending += 1
                pause(min(SocketClient.pickPollDelay(afterPendingPoll: pending), max(remaining, 0)))
            default: throw Abstained()
            }
        }
    }

    private func pause(_ seconds: TimeInterval) {
        if let pause = environment.pause { return pause(seconds) }
        _ = wake.wait(timeout: .now() + seconds)
    }
}

/// `agent-question` is the PreToolUse hook Help ▸ Install Agent Status Hooks gives Claude Code's AskUserQuestion. It prints
/// the answer given on the phone showing the pane, or nothing, which leaves the question to Claude. It always exits 0.
struct AgentQuestion: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agent-question",
        abstract: "Answer Claude Code's question from the phone showing its pane (a PreToolUse hook, payload on stdin).",
        shouldDisplay: false
    )

    /// callSeconds bounds each socket call, so a stalled host never holds Claude past it.
    static let callSeconds: TimeInterval = 5

    @OptionGroup var options: BasicOptions

    static func place(environment: [String: String]) -> AgentQuestionRunner.Place? {
        guard let session = environment["AGTERM_SESSION_ID"], !session.isEmpty,
              let pane = environment["AGTERM_PANE_ID"], !pane.isEmpty else { return nil }
        return AgentQuestionRunner.Place(session: session, paneID: pane)
    }

    /// phonePaired is whether `keysFile` holds a phone entry agterm wrote; a question is held only for a phone, so
    /// without one the call is left to Claude before the payload or transcript is read.
    static func phonePaired(keysFile: URL) -> Bool {
        !((try? AuthorizedPhones(file: keysFile).list()) ?? []).isEmpty
    }

    func run() throws {
        guard isatty(STDIN_FILENO) == 0, let place = Self.place(environment: ProcessInfo.processInfo.environment),
              Self.phonePaired(keysFile: HostIdentity.current().defaultKeysFile),
              let payload = BoundedInput.read(from: STDIN_FILENO, limit: ControlWire.maxRequestLineBytes,
                                              until: Date().addingTimeInterval(Self.callSeconds)),
              var call = AgentQuestionCall(payload: payload) else { return }
        call.context = call.transcript.flatMap { AgentTranscript.excerpt($0) }
        let client = SocketClient(path: options.socketPath(), callTimeout: Self.callSeconds)
        let runner = AgentQuestionRunner(call: call, place: place, environment: .init(send: client.send))
        var sources: [DispatchSourceSignal] = []
        for stop in [SIGTERM, SIGINT, SIGHUP] {
            signal(stop, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: stop, queue: .global())
            source.setEventHandler { runner.stop() }
            source.resume()
            sources.append(source)
        }
        if let output = runner.run() { print(output) }
        sources.forEach { $0.cancel() }
    }
}
