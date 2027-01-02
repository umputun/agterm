import agtermCore
import ArgumentParser
import Foundation

struct ReviewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "review",
        abstract: "Ask the user to review a document, a diff or a folder's files in agterm, and read the notes and answers.",
        subcommands: [Open.self, Show.self, Note.self, Answer.self, Submit.self, Cancel.self, Result.self, Move.self,
                      Later.self])

    struct Open: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Open a review of FILE, with --diff of the changes git diff reports, or with --folder of a folder's files, and print its id.",
            discussion: """
                --diff takes revisions as git diff does, then paths after --:

                  agtermctl review open --diff HEAD~1 -- src

                --folder shows exactly DIR, a worktree included, as a tree; a card or a note names the path of a file in it.

                The review keeps a copy of what it shows, so later edits to the file do not move the user's notes. With \
                --wait the command prints the id on stderr, waits, prints the answer, and exits 0 when submitted, 2 when \
                cancelled, 1 on error.
                """)
        // the parser takes no list of paths after a list of revisions, and git diff compares at most two
        @Argument(help: "The document to review; with --diff, a revision or a range.") var file: String?
        @Argument(help: "With --diff, the revision to compare the first one with.") var revision: String?
        @Argument(parsing: .postTerminator, help: "With --diff, the paths to review.") var paths: [String] = []
        @Flag(name: .long, help: "Review the changes git diff reports in the current directory.") var diff = false
        @Flag(name: .long, help: "With --diff, review the staged changes.") var staged = false
        @Flag(name: .long, help: "Review an HTML file as the page it renders, not as source.") var render = false
        @Option(name: .long, help: "Review the files of this folder, shown as a tree.") var folder: String?
        @Option(name: .long, help: "A JSON file with the questions, remarks and change notes to pin to the text.") var cards: String?
        @Option(name: .long, help: "The title shown over the review.") var title: String?
        @Option(name: .long, help: "A word of your own for what the review is, given back by review show and tree.") var tag: String?
        @Option(name: .long, help: "Cover one split pane (left/primary/top or right/split/bottom) instead of the whole session.") var pane: String?
        @Option(name: .long, help: "Panel size as a percentage of the session, 1...100.") var sizePercent: Int?
        @Flag(name: .long, help: "Size the panel to a short text.") var fit = false
        @Option(name: .long, help: "Target session id, unique prefix, or 'active' (defaults to the session of the calling pane, else 'active').")
        var target: String?
        @Flag(name: .long, help: "Wait for the user and print the answer.") var wait = false
        @OptionGroup var options: ClientOptions

        var arguments: [String] { [file, revision].compactMap(\.self) }

        func validate() throws {
            try Session.Overlay.validateSplitPane(pane)
            if let folder {
                if folder.isEmpty { throw ValidationError("--folder needs a folder") }
                if diff || staged || render || fit { throw ValidationError("--folder takes no --diff, --staged, --render or --fit") }
                guard arguments.isEmpty, paths.isEmpty else { throw ValidationError("--folder takes no file to review") }
                return
            }
            if diff {
                if render { throw ValidationError("--render reviews an HTML file, not a diff") }
                return
            }
            if staged { throw ValidationError("--staged requires --diff") }
            guard arguments.count == 1, paths.isEmpty else { throw ValidationError("name one file to review, or use --diff or --folder") }
        }

        func run() throws {
            let client = SocketClient(path: options.socketPath())
            let reply = try open(client)
            guard reply.response.ok, wait else {
                SocketClient.printResponse(reply, json: options.json, echoID: true)
                if !reply.response.ok { throw ExitCode.failure }
                return
            }
            guard let id = reply.response.result?.id else { throw SocketClientError("review.open result missing the id") }
            ModalCommandRunner.writeStandardError(id)
            try ReviewResultRunner(json: options.json, send: ReviewResultRunner.waiting(options.socketPath()).send).wait(id)
        }

        private func open(_ client: SocketClient) throws -> SocketReply {
            let patch = diff ? try GitDiff(revisions: arguments, paths: paths, staged: staged).write() : nil
            // agterm reads its files before it answers
            defer { patch.map { try? FileManager.default.removeItem(at: $0) } }
            return try client.send(makeRequest(patch: patch?.path, environment: ProcessInfo.processInfo.environment))
        }

        func makeRequest(patch: String?, environment: [String: String]) -> ControlRequest {
            let request: ReviewOpenRequest
            if let patch {
                let command = GitDiff(revisions: arguments, paths: paths, staged: staged).description
                request = ReviewOpenRequest(kind: .diff, file: patch, path: command, title: title,
                                            cards: cards.map(Session.Overlay.absolutePath), fit: fit ? true : nil, tag: tag)
            } else if let folder {
                let root = Session.Overlay.absolutePath(folder)
                request = ReviewOpenRequest(kind: .folder, file: root, path: root, title: title, cards: cards.map(Session.Overlay.absolutePath), tag: tag)
            } else {
                let file = Session.Overlay.absolutePath(arguments[0])
                request = ReviewOpenRequest(kind: render ? .html : .document, file: file, path: file, title: title,
                                            cards: cards.map(Session.Overlay.absolutePath), fit: fit ? true : nil, tag: tag)
            }
            var args = ControlArgs(sizePercent: sizePercent, pane: pane)
            args.review = ControlReviewArgs(open: request)
            // an agent in the background asks over its own session, never the one the user is looking at
            let own = options.window == nil ? environment["AGTERM_SESSION_ID"].flatMap { $0.isEmpty ? nil : $0 } : nil
            return ControlRequest(cmd: .reviewOpen, target: target ?? own ?? "active", args: options.withWindow(args))
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print a review with the notes and answers it holds so far.")
        @Argument(help: "The review's id or a unique prefix of it.") var id: String
        @Flag(name: .long, help: "Print the reviewed text instead, a diff with three lines around each change; with --json, add it as content.")
        var content = false
        @Option(name: .long, help: "With --content in a review of a folder, the file whose copy to print.") var path: String?
        @OptionGroup var options: BasicOptions

        func validate() throws {
            if path != nil, !content { throw ValidationError("--path needs --content") }
        }

        func run() throws {
            let request = ReviewCommand.request(.reviewShow, ControlReviewArgs(id: id, content: content ? true : nil, path: path))
            let reply = try SocketClient(path: options.socketPath()).send(request)
            guard !options.json, reply.response.ok, let review = reply.response.result?.review else {
                SocketClient.printResponse(reply, json: options.json)
                if !reply.response.ok { throw ExitCode.failure }
                return
            }
            if let text = review.content {
                print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
            } else {
                print(ReviewFormatter.text(review))
            }
        }
    }

    struct Note: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Write a note into a review, replacing the one at that place; an empty TEXT removes it.")
        @Argument(help: "The review's id or a unique prefix of it.") var id: String
        @Argument(help: "The note.") var text: String
        @Option(name: .long, help: "The file inside a diff or a folder.") var path: String?
        @Flag(name: .long, help: "Write about the whole document, or the whole file --path names.") var file = false
        @Option(name: .long, help: "The lines the note is about, N or N-M.") var lines: String?
        @Option(name: .long, help: "The side of a diff the lines count on, old or new (default new).") var side: String?
        @OptionGroup var options: BasicOptions

        func validate() throws { _ = try anchor() }

        private func anchor() throws -> ReviewAnchor {
            guard file == (lines == nil) else { throw ValidationError("use either --file or --lines") }
            if side != nil, path == nil || file { throw ValidationError("--side needs --path and --lines") }
            guard let lines else { return ReviewAnchor(path: path) }
            guard let range = ReviewLines(lines) else { throw ValidationError("--lines must be N or N-M") }
            guard let named = ReviewSide(rawValue: side ?? "new") else { throw ValidationError("--side must be old or new") }
            return ReviewAnchor(path: path, side: path == nil ? nil : named, lines: range)
        }

        func makeRequest() throws -> ControlRequest {
            ReviewCommand.request(.reviewNote, ControlReviewArgs(id: id, anchor: try anchor(), text: text))
        }
    }

    struct Answer: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Answer a card of a review, or with --answers several at once, replacing the answers.")
        @Argument(help: "The review's id or a unique prefix of it.") var id: String
        @Argument(help: "The card, such as A1.") var card: String?
        @Option(name: .long, help: "Pick this option by its label; repeat it on a multiple choice.") var pick: [String] = []
        @Flag(name: .long, help: "Pick none of a multiple choice's options.") var none = false
        @Option(name: .long, help: "Reply in words.") var text: String?
        @Flag(name: .long, help: "Take the answer back.") var clear = false
        @OptionGroup var together: AnswersOptions
        @OptionGroup var options: BasicOptions

        func validate() throws {
            let answers = !pick.isEmpty || none || text != nil
            if together.answers != nil {
                guard card == nil, !answers, !clear else { throw ValidationError("--answers takes no CARD and no other answer") }
                guard try together.read()?.cards.isEmpty == false else { throw ValidationError("--answers names no card") }
                return
            }
            guard card != nil else { throw ValidationError("name a card, or use --answers") }
            guard answers != clear else { throw ValidationError("use --pick, --none or --text to answer, or --clear alone") }
        }

        func makeRequest() throws -> ControlRequest {
            let one = card.map { [$0: ReviewAnswers.Answer(picks: pick, text: text, none: none)] }
            let answers = try one.map { ReviewAnswers(revision: together.revision, cards: $0) } ?? together.read()
            return ReviewCommand.request(.reviewAnswer, ControlReviewArgs(id: id, answers: answers))
        }
    }

    struct Submit: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Submit a review as it is now, as its Submit button would, or with --answers in one step.")
        @Argument(help: "The review's id or a unique prefix of it.") var id: String
        @OptionGroup var together: AnswersOptions
        @OptionGroup var options: BasicOptions

        func validate() throws { _ = try together.read() }

        func makeRequest() throws -> ControlRequest {
            ReviewCommand.request(.reviewSubmit, ControlReviewArgs(id: id, answers: try together.read()))
        }
    }

    /// AnswersOptions are answers to several cards that a review takes together or not at all.
    struct AnswersOptions: ParsableArguments {
        @Option(name: .long, help: ArgumentHelp(#"Answers by card, such as {"A1": {"picks": ["Yes"]}, "A2": {"text": "later"}}; also "none": true."#, valueName: "json"))
        var answers: String?
        @Option(name: .long, help: "Refuse when the review has changed since this revision, which review show prints.") var revision: Int?

        func read() throws -> ReviewAnswers? {
            guard let answers else { return revision.map { ReviewAnswers(revision: $0) } }
            do {
                return ReviewAnswers(revision: revision, cards: try JSONDecoder().decode([String: ReviewAnswers.Answer].self, from: Data(answers.utf8)))
            } catch DecodingError.dataCorrupted(let context) {
                throw ValidationError("--answers: \(context.debugDescription)")
            } catch {
                throw ValidationError("--answers is not a JSON object of cards and their answers")
            }
        }
    }

    struct Cancel: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Cancel a review at once, notes and answers included.")
        @Argument(help: "The review's id or a unique prefix of it.") var id: String
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest { ReviewCommand.request(.reviewCancel, ControlReviewArgs(id: id)) }
    }

    struct Result: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print the answer of an ended review.",
            discussion: """
                Prints the notes as plain records, or a JSON object when the review had cards or with --json. Exits 0 when \
                submitted, 2 when cancelled, 1 on error and while the review is open. agterm keeps the newest 32 answers.
                """)
        @Argument(help: "The review's id or a unique prefix of it.") var id: String
        @Flag(name: .long, help: "Wait for the user while the review is open, an agterm restart included.") var wait = false
        @OptionGroup var options: BasicOptions

        func run() throws {
            let path = options.socketPath()
            let client = wait ? ReviewResultRunner.waiting(path) : SocketClient(path: path)
            let runner = ReviewResultRunner(json: options.json, send: client.send)
            if wait { try runner.wait(id) } else { try runner.read(id) }
        }
    }

    struct Move: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show an open review over another session of its window, or bring it back to its own one.",
            discussion: """
                The review still belongs to the session it was opened on, and its notes and answers go with it. It takes the \
                other session's whole-session overlay, which must be free. It goes back when that overlay is closed, when \
                that session closes, and when agterm restarts.
                """)
        @Argument(help: "The review's id or a unique prefix of it.") var id: String
        @Option(name: .long, help: "The session to show it over: its id, a unique prefix, or 'active'. The review's own session brings it back.")
        var target: String
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest {
            var request = ReviewCommand.request(.reviewMove, ControlReviewArgs(id: id))
            request.target = target
            return request
        }
    }

    struct Later: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Mark a review as one the user will answer later, and bring it back to its own session.")
        @Argument(help: "The review's id or a unique prefix of it.") var id: String
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest { ReviewCommand.request(.reviewLater, ControlReviewArgs(id: id)) }
    }

    static func request(_ command: Command, _ review: ControlReviewArgs) -> ControlRequest {
        var args = ControlArgs()
        args.review = review
        return ControlRequest(cmd: command, args: args)
    }
}

/// ReviewResultRunner reads a review's answer by id, with the transport, sleep and output injected.
struct ReviewResultRunner {
    /// retryBudget is how long a wait outlasts an agterm that does not answer, in seconds.
    static let retryBudget: TimeInterval = 600
    static let retryDelay: TimeInterval = 1

    /// waiting is a client for the polls of a wait: one that hangs is given up and tried again.
    static func waiting(_ path: String) -> SocketClient { SocketClient(path: path, callTimeout: 30) }

    let json: Bool
    let send: (ControlRequest) throws -> SocketReply
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    var output: (String) -> Void = { print($0, terminator: $0.hasSuffix("\n") ? "" : "\n") }
    var errorOutput: (String) -> Void = ModalCommandRunner.writeStandardError

    func read(_ id: String) throws {
        guard let answer = try poll(id) else {
            errorOutput("error: the review is still open")
            throw ExitCode.failure
        }
        try finish(answer)
    }

    func wait(_ id: String) throws {
        var polls = 0
        var silentSince: TimeInterval?
        while true {
            let answer: ReviewAnswer?, started = now()
            do {
                answer = try poll(id)
            } catch let error as SocketClientError {
                let since = silentSince ?? started
                guard now() - since < Self.retryBudget else {
                    errorOutput("error: agterm does not answer (\(error)); read the answer later with: agtermctl review result \(id) --wait")
                    throw ExitCode.failure
                }
                silentSince = since
                sleep(Self.retryDelay)
                continue
            }
            silentSince = nil
            if let answer { return try finish(answer) }
            polls += 1
            sleep(SocketClient.pickPollDelay(afterPendingPoll: polls))
        }
    }

    private func poll(_ id: String) throws -> ReviewAnswer? {
        let reply = try send(ReviewCommand.request(.reviewResult, ControlReviewArgs(id: id)))
        if reply.response.unanswered == true { throw SocketClientError(reply.response.error ?? "no answer") }
        guard reply.response.ok, let review = reply.response.result?.review else {
            errorOutput(reply.response.ok ? "error: review.result missing the review" : SocketClient.formatResponse(reply.response))
            throw ExitCode.failure
        }
        return review.answer
    }

    private func finish(_ answer: ReviewAnswer) throws {
        let text = json ? answer.json : answer.outcome == .submitted ? answer.text : ""
        if !text.isEmpty { output(text) }
        if answer.outcome == .cancelled { throw ExitCode(rawValue: 2) }
    }
}

/// GitDiff is the change set `review open --diff` shows.
struct GitDiff: CustomStringConvertible {
    let revisions: [String]
    let paths: [String]
    let staged: Bool

    /// description is the command as the user would type it, naming the reviewed changes in the answer.
    var description: String {
        let words = ["git", "-C", FileManager.default.currentDirectoryPath, "diff"] + (staged ? ["--staged"] : []) + revisions
            + (paths.isEmpty ? [] : ["--"] + paths)
        return words.map(Self.quoted).joined(separator: " ")
    }

    /// arguments fix the form of the patch whatever the user's git config says, and run no program it names. A revision
    /// that looks like an option is refused, since `--output` or `--ext-diff` would undo that.
    func arguments() throws -> [String] {
        if let option = revisions.first(where: { $0.hasPrefix("-") }) { throw ValidationError("not a revision: \(option)") }
        return ["-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--no-relative", "--submodule=short",
                "-U1000000", "--src-prefix=a/", "--dst-prefix=b/"] + (staged ? ["--cached"] : []) + revisions + ["--"] + paths
    }

    /// write runs git here and returns the file its patch is in, which the caller removes.
    func write() throws -> URL {
        let arguments = try arguments()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-review-\(UUID().uuidString).diff")
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw SocketClientError("cannot write \(file.path)")
        }
        do {
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            let errors = Pipe(), git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            git.arguments = ["git"] + arguments
            git.standardInput = FileHandle.nullDevice
            git.standardOutput = output
            git.standardError = errors
            try git.run()
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            git.waitUntilExit()
            guard git.terminationStatus == 0 else {
                throw SocketClientError("git diff failed: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    }

    private static func quoted(_ word: String) -> String {
        guard word.isEmpty || word.contains(where: { !($0.isASCII && ($0.isLetter || $0.isNumber)) && !"@%+=:,./-_".contains($0) }) else { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

enum ReviewFormatter {
    /// text is a review for reading: its state, every card with its answer, then the notes.
    static func text(_ review: ControlReview) -> String {
        var lines = ["\(review.title) [\(review.state)]", "id: \(review.id)", "path: \(review.path)", "revision: \(review.revision)"]
        if let tag = review.tag { lines.append("tag: \(tag)") }
        if let session = review.shownOver { lines.append("shown over: \(session)") }
        if let later = review.later { lines.append("later: \(Date(timeIntervalSince1970: later).formatted(.iso8601))") }
        if review.unsaved == true { lines.append("not saved: the last change is only in memory") }
        if let answer = review.answer { return (lines + ["", answer.text]).joined(separator: "\n") }
        for card in review.cards ?? [] {
            let place = [card.anchor.path, card.anchor.side?.rawValue, card.anchor.lines?.label].compactMap { $0 }.joined(separator: ":")
            lines += ["", "\(card.id) \(card.kind.rawValue)" + (place.isEmpty ? "" : " at \(place)"), indented(card.text)]
            lines += card.options.map { "  - \($0.label)" + ($0.recommended ? " (recommended)" : "") }
            guard let reply = review.draft?.replies[card.id] else { continue }
            if !reply.picks.isEmpty { lines.append("  picked: \(reply.picks.joined(separator: ", "))") }
            if reply.none { lines.append("  picked: none of these") }
            if !reply.text.isEmpty { lines += ["  reply:", indented(reply.text)] }
        }
        for note in review.draft?.notes ?? [] {
            let place = [note.anchor.path, note.anchor.side?.rawValue, note.anchor.lines?.label].compactMap { $0 }.joined(separator: ":")
            lines += ["", "note on \(place.isEmpty ? "the whole document" : place)", indented(note.text)]
        }
        return lines.joined(separator: "\n")
    }

    private static func indented(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n")
    }
}
