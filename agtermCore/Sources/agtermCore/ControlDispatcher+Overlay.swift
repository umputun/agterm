import Foundation

extension ControlDispatcher {
    /// Validates the overlay commands before the host resolves the session or touches its slots.
    func dispatchSessionOverlayCommand(_ request: ControlRequest) async -> ControlResponse {
        switch request.cmd {
        case .sessionOverlayOpenFile:
            return await dispatchSessionOverlayOpenFile(request)
        case .sessionOverlayDiff:
            return await dispatchSessionOverlayDiff(request)
        case .sessionOverlayOpen:
            if let args = request.args, args.session != nil || args.titleBar == true {
                return openSessionPanel(request.target, args: args)
            }
            let command = request.args?.command ?? ""
            let page: HtmlSource?
            switch Self.overlayContent(command: command, args: request.args) {
            case .rejected(let response): return response
            case .program: page = nil
            case .page(let source): page = source
            }
            let esc = request.args?.esc.flatMap(PageEscape.init)
            if request.args?.esc != nil {
                guard page?.kind == .url else { return ControlResponse(ok: false, error: OverlayHtmlError.escRequiresURL) }
                guard esc != nil else { return ControlResponse(ok: false, error: OverlayHtmlError.escValue) }
            }
            if let color = request.args?.color, !WatermarkConfig.isValidColorHex(color) {
                return ControlResponse(ok: false, error: "invalid color: \(color) (#rrggbb)")
            }
            let pane: OverlayPane?
            switch parseOverlayPane(request.args?.pane) {
            case .rejected(let response): return response
            case .pane(let parsed): pane = parsed
            }
            if pane != nil, request.args?.sizePercent != nil {
                return ControlResponse(ok: false, error: PaneOverlayError.sizePercentConflict)
            }
            let points = OverlayPointSize(width: request.args?.width, height: request.args?.height)
            if pane != nil, !points.isEmpty {
                return ControlResponse(ok: false, error: PaneOverlayError.pointsConflict)
            }
            if let percent = request.args?.sizePercent, !(1...100).contains(percent) {
                return ControlResponse(ok: false, error: "session.overlay.open: --size-percent must be 1...100")
            }
            if let failure = Self.overlayPointFailure(points) { return failure }
            if !points.isEmpty, request.args?.sizePercent == nil {
                return ControlResponse(ok: false, error: OverlayPointError.needsPercent)
            }
            let textLog = page?.textPath == nil ? nil : Self.textLog(request.args)
            return actions.openSessionOverlay(request.target, window: request.args?.window,
                                              options: ControlSessionOverlayOpenOptions(
                                                command: command,
                                                cwd: page == nil ? request.args?.cwd : nil,
                                                wait: request.args?.wait ?? false,
                                                sizePercent: request.args?.sizePercent,
                                                backgroundColor: request.args?.color,
                                                follow: request.args?.follow ?? false,
                                                pane: pane,
                                                page: page,
                                                navigation: request.args?.navigation ?? false,
                                                javascript: request.args?.javascript ?? false,
                                                acceptFiles: request.args?.acceptFiles ?? false,
                                                fileDrops: request.args?.fileDrops ?? false,
                                                chromeless: request.args?.chromeless ?? false,
                                                persistent: request.args?.persistent ?? false,
                                                browse: request.args?.browse ?? false,
                                                esc: esc,
                                                ctrlTab: request.args?.ctrlTab ?? false, pageKeysFirst: request.args?.pageKeysFirst ?? false,
                                                points: points,
                                                textLog: textLog
                                              ))
        case .sessionOverlayReload:
            switch parseOverlayPane(request.args?.pane) {
            case .rejected(let response): return response
            case .pane(let pane):
                return actions.reloadSessionOverlay(request.target, window: request.args?.window, pane: pane,
                                                    current: request.args?.current ?? false)
            }
        case .sessionOverlayNavigate:
            guard let navigation = request.args?.to.flatMap(HtmlNavigation.init(rawValue:)) else {
                return ControlResponse(ok: false, error: OverlayHtmlError.navigation)
            }
            switch parseOverlayPane(request.args?.pane) {
            case .rejected(let response): return response
            case .pane(let pane):
                return actions.navigateSessionOverlay(request.target, window: request.args?.window, pane: pane,
                                                      navigation: navigation)
            }
        case .sessionOverlayClose:
            switch parseOverlayPane(request.args?.pane) {
            case .rejected(let response): return response
            case .pane(let pane):
                return await actions.closeSessionOverlay(request.target, window: request.args?.window, pane: pane)
            }
        case .sessionOverlayResize:
            // pane overlays are always full, so ANY `--pane` is refused here, valid spelling or not.
            if request.args?.pane != nil {
                return ControlResponse(ok: false, error: PaneOverlayError.resizeUnsupported)
            }
            let wantsFull = request.args?.full == true
            let percent = request.args?.sizePercent
            let points = OverlayPointSize(width: request.args?.width, height: request.args?.height)
            if wantsFull, percent != nil {
                return ControlResponse(ok: false, error: "session.overlay.resize: --full is mutually exclusive with --size-percent")
            }
            if wantsFull, !points.isEmpty {
                return ControlResponse(ok: false, error: OverlayPointError.fullConflict)
            }
            if !wantsFull, percent == nil, points.isEmpty {
                return ControlResponse(ok: false, error: "session.overlay.resize requires --size-percent, --width/--height or --full")
            }
            if let percent, !(1...100).contains(percent) {
                return ControlResponse(ok: false, error: "session.overlay.resize: --size-percent must be 1...100")
            }
            if let failure = Self.overlayPointFailure(points) { return failure }
            if points.isEmpty {
                return actions.resizeSessionOverlay(request.target, window: request.args?.window,
                                                    sizePercent: wantsFull ? nil : percent)
            }
            return actions.resizeSessionOverlay(request.target, window: request.args?.window,
                                                sizePercent: percent, points: points)
        case .sessionOverlayResult:
            if let page = request.args?.page {
                guard let id = UUID(uuidString: page) else { return ControlResponse(ok: false, error: OverlayHtmlError.invalidPageID) }
                return actions.htmlPageResult(id)
            }
            switch parseOverlayPane(request.args?.pane) {
            case .rejected(let response): return response
            case .pane(let pane):
                return actions.sessionOverlayResult(request.target, window: request.args?.window, pane: pane)
            }
        case .sessionOverlaySubmit:
            guard let value = request.args?.value else { return ControlResponse(ok: false, error: OverlayHtmlError.submitValue) }
            switch parseOverlayPane(request.args?.pane) {
            case .rejected(let response): return response
            case .pane(let pane):
                return actions.submitSessionOverlay(request.target, window: request.args?.window, pane: pane, value: value)
            }
        case .sessionOverlayCopy:
            switch parseOverlayPane(request.args?.pane) {
            case .rejected(let response): return response
            case .pane(let pane):
                return actions.copySessionOverlaySelection(request.target, window: request.args?.window, pane: pane)
            }
        case .sessionOverlayText:
            return dispatchSessionOverlayText(request)
        case .sessionOverlayHide, .sessionOverlayShow, .sessionOverlayToggle:
            let mode: OverlayVisibilityMode = request.cmd == .sessionOverlayHide ? .hide
                : (request.cmd == .sessionOverlayShow ? .show : .toggle)
            switch parseOverlayPane(request.args?.pane) {
            case .rejected(let response): return response
            case .pane(let pane):
                return actions.setSessionOverlayVisibility(request.target, window: request.args?.window, pane: pane,
                                                           mode: mode)
            }
        case .sessionOverlayJobRun:
            guard let job = request.target?.trimmedOrNil else {
                return ControlResponse(ok: false, error: "session.overlay.job.run requires a job id")
            }
            guard UUID(uuidString: job) != nil else { return ControlResponse(ok: false, error: "invalid job id") }
            return actions.claimOverlayJob(job, token: request.args?.token)
        case .sessionOverlayCall:
            return await dispatchPageCall(request)
        case .sessionOverlayPageServe:
            guard let token = request.target?.trimmedOrNil else {
                return ControlResponse(ok: false, error: "session.overlay.page.serve requires a page token")
            }
            guard UUID(uuidString: token) != nil else { return ControlResponse(ok: false, error: "invalid page token") }
            return actions.claimPageServe(token)
        default:
            preconditionFailure("dispatchSessionOverlayCommand called for \(request.cmd.rawValue)")
        }
    }

    enum OverlayContent {
        case rejected(ControlResponse)
        case program
        case page(HtmlSource)
    }

    private func openSessionPanel(_ target: String?, args: ControlArgs) -> ControlResponse {
        guard let session = args.session else { return ControlResponse(ok: false, error: SessionPanelError.titleBarWithoutSession) }
        let allowed = ControlArgs(sizePercent: args.sizePercent, follow: args.follow, window: args.window,
                                  width: args.width, height: args.height, session: session, titleBar: args.titleBar)
        guard args == allowed else { return ControlResponse(ok: false, error: SessionPanelError.options) }
        if let percent = args.sizePercent, !(1...100).contains(percent) {
            return ControlResponse(ok: false, error: "session.overlay.open: --size-percent must be 1...100")
        }
        let points = OverlayPointSize(width: args.width, height: args.height)
        if let failure = Self.overlayPointFailure(points) { return failure }
        return actions.openSessionPanel(target, window: args.window, options: ControlSessionPanelOpenOptions(
            session: session, sizePercent: args.sizePercent ?? SessionPanel.defaultSizePercent, points: points,
            titleBar: args.titleBar ?? false, follow: args.follow ?? false))
    }

    private static func overlayPointFailure(_ points: OverlayPointSize) -> ControlResponse? {
        guard [points.width, points.height].allSatisfy({ ($0 ?? 1) > 0 }) else {
            return ControlResponse(ok: false, error: OverlayPointError.notPositive)
        }
        return nil
    }

    // the options only a text page takes, refused ahead of any source so a request with no text file is answered
    private static func textOnlyRefusal(_ args: ControlArgs?) -> String? {
        guard args?.textFile == nil else { return nil }
        if args?.line != nil { return OverlayHtmlError.lineWithoutText }
        if args?.tail != nil || args?.followFile == true { return OverlayHtmlError.tailWithoutText }
        return nil
    }

    // the paths reach the page only through its own script
    private static func acceptFilesRefusal(_ args: ControlArgs?) -> String? {
        guard args?.acceptFiles == true, args?.image == nil, args?.markdownFile == nil, args?.textFile == nil, args?.pdf == nil, args?.folder == nil
        else { return nil }
        if args?.html == nil { return OverlayHtmlError.acceptFilesRequiresHtml }
        return args?.javascript == true ? nil : OverlayHtmlError.acceptFilesRequiresJS
    }

    private static func fileDropsRefusal(_ args: ControlArgs?) -> String? {
        guard args?.fileDrops == true, args?.url == nil || args?.javascript != true || args?.chromeless != true else { return nil }
        return OverlayHtmlError.fileDropsRequires
    }

    static func overlayContent(command: String, args: ControlArgs?) -> OverlayContent {
        let reject = { (error: String) in OverlayContent.rejected(ControlResponse(ok: false, error: error)) }
        if let error = textOnlyRefusal(args) ?? acceptFilesRefusal(args) ?? fileDropsRefusal(args) { return reject(error) }
        if args?.ctrlTab == true, args?.javascript != true { return reject(OverlayHtmlError.ctrlTabRequiresJS) }
        if args?.pageKeysFirst == true, args?.javascript != true { return reject(OverlayHtmlError.pageKeysFirstRequiresJS) }
        if let content = fileContent(command: command, args: args) { return content }
        switch (args?.html, args?.url) {
        case (nil, nil):
            if args?.navigation == true { return reject(OverlayHtmlError.navigationWithoutPage) }
            if args?.javascript == true { return reject(OverlayHtmlError.javascriptWithoutPage) }
            if args?.chromeless == true { return reject(OverlayHtmlError.chromelessRequiresFile) }
            if args?.persistent == true { return reject(OverlayHtmlError.persistentRequiresURL) }
            if args?.browse == true { return reject(OverlayHtmlError.browseRequiresURL) }
            return command.isEmpty ? reject("session.overlay.open requires a command") : .program
        case (.some, .some):
            return reject(OverlayHtmlError.htmlAndURL)
        case (.some(let html), nil):
            if !command.isEmpty { return reject(OverlayHtmlError.commandAndHtml) }
            if args?.wait == true { return reject(OverlayHtmlError.waitWithHtml) }
            if args?.chromeless == true, args?.navigation == true { return reject(OverlayHtmlError.chromelessWithNavigation) }
            if args?.persistent == true { return reject(OverlayHtmlError.persistentRequiresURL) }
            if args?.browse == true { return reject(OverlayHtmlError.browseRequiresURL) }
            if let error = HtmlOverlay.grantError(file: html, grantRoot: args?.cwd) {
                return reject("session.overlay.open: \(error)")
            }
            return .page(.file(path: html, grantRoot: args?.cwd))
        case (nil, .some(let text)):
            if !command.isEmpty { return reject(OverlayHtmlError.commandAndURL) }
            if args?.wait == true { return reject(OverlayHtmlError.waitWithURL) }
            if args?.cwd != nil { return reject(OverlayHtmlError.cwdWithURL) }
            if args?.chromeless == true, args?.navigation == true { return reject(OverlayHtmlError.chromelessWithNavigation) }
            if args?.chromeless == true, args?.browse == true { return reject(OverlayHtmlError.chromelessWithBrowse) }
            guard let url = HtmlSource.webURL(text) else { return reject(OverlayHtmlError.invalidURL) }
            if args?.chromeless == true, !HtmlSource.isLoopback(text) { return reject(OverlayHtmlError.chromelessRequiresLoopback) }
            return .page(.url(url))
        }
    }

    // a page read from one local file or folder; nil when the request names none
    private static func fileContent(command: String, args: ControlArgs?) -> OverlayContent? {
        let oneSource = OverlayContent.rejected(ControlResponse(ok: false, error: OverlayHtmlError.oneSource))
        if let folder = args?.folder {
            let others: [Any?] = [args?.html, args?.url, args?.image, args?.markdownFile, args?.textFile, args?.pdf]
            guard command.isEmpty, others.allSatisfy({ $0 == nil }) else { return oneSource }
            return folderContent(folder, args: args)
        }
        if let pdf = args?.pdf {
            let others: [Any?] = [args?.html, args?.url, args?.image, args?.markdownFile, args?.textFile]
            guard command.isEmpty, others.allSatisfy({ $0 == nil }) else { return oneSource }
            return pdfContent(pdf, args: args)
        }
        if let image = args?.image {
            guard command.isEmpty, args?.html == nil, args?.url == nil, args?.markdownFile == nil, args?.textFile == nil else {
                return oneSource
            }
            return imageContent(image, args: args)
        }
        if let markdown = args?.markdownFile {
            guard command.isEmpty, args?.html == nil, args?.url == nil, args?.textFile == nil else { return oneSource }
            return markdownContent(markdown, args: args)
        }
        if let text = args?.textFile {
            guard command.isEmpty, args?.html == nil, args?.url == nil else { return oneSource }
            return textContent(text, args: args)
        }
        return nil
    }

    private static func imageContent(_ path: String, args: ControlArgs?) -> OverlayContent {
        let reject = { (error: String) in OverlayContent.rejected(ControlResponse(ok: false, error: error)) }
        let flags = [args?.wait, args?.navigation, args?.javascript, args?.acceptFiles, args?.chromeless, args?.persistent, args?.browse]
        if args?.cwd != nil || flags.contains(true) { return reject(OverlayHtmlError.imageOptions) }
        guard path.hasPrefix("/") else { return reject(OverlayHtmlError.imageNotAbsolute) }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard LinkPolicy.imageExtensions.contains(url.pathExtension.lowercased()) else {
            return reject(OverlayHtmlError.imageType)
        }
        return .page(.image(path: url.path))
    }

    private static func pdfContent(_ path: String, args: ControlArgs?) -> OverlayContent {
        let reject = { (error: String) in OverlayContent.rejected(ControlResponse(ok: false, error: error)) }
        let flags = [args?.wait, args?.navigation, args?.javascript, args?.acceptFiles, args?.chromeless, args?.persistent, args?.browse]
        if args?.cwd != nil || flags.contains(true) { return reject(OverlayHtmlError.pdfOptions) }
        guard path.hasPrefix("/") else { return reject(OverlayHtmlError.pdfNotAbsolute) }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard PdfPage.extensions.contains(url.pathExtension.lowercased()) else { return reject(OverlayHtmlError.pdfType) }
        return .page(.pdf(path: url.path))
    }

    private static func folderContent(_ path: String, args: ControlArgs?) -> OverlayContent {
        let reject = { (error: String) in OverlayContent.rejected(ControlResponse(ok: false, error: error)) }
        let flags = [args?.wait, args?.navigation, args?.javascript, args?.acceptFiles, args?.chromeless, args?.persistent, args?.browse]
        if args?.cwd != nil || flags.contains(true) { return reject(OverlayHtmlError.folderOptions) }
        guard path.hasPrefix("/") else { return reject(OverlayHtmlError.folderNotAbsolute) }
        return .page(.files(root: URL(fileURLWithPath: path).standardizedFileURL.path))
    }

    private static func markdownContent(_ path: String, args: ControlArgs?) -> OverlayContent {
        let reject = { (error: String) in OverlayContent.rejected(ControlResponse(ok: false, error: error)) }
        let flags = [args?.wait, args?.javascript, args?.acceptFiles, args?.chromeless, args?.persistent, args?.browse]
        if args?.cwd != nil || flags.contains(true) { return reject(OverlayHtmlError.markdownOptions) }
        guard path.hasPrefix("/") else { return reject(OverlayHtmlError.markdownNotAbsolute) }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard LinkPolicy.markdownExtensions.contains(url.pathExtension.lowercased()) else {
            return reject(OverlayHtmlError.markdownType)
        }
        return .page(.markdown(path: url.path))
    }

    private static func textContent(_ path: String, args: ControlArgs?) -> OverlayContent {
        let reject = { (error: String) in OverlayContent.rejected(ControlResponse(ok: false, error: error)) }
        let flags = [args?.wait, args?.navigation, args?.javascript, args?.acceptFiles, args?.chromeless, args?.persistent, args?.browse]
        if args?.cwd != nil || flags.contains(true) { return reject(OverlayHtmlError.textOptions) }
        guard path.hasPrefix("/") else { return reject(OverlayHtmlError.textNotAbsolute) }
        if let line = args?.line, line < 1 { return reject(OverlayHtmlError.lineNotPositive) }
        if args?.tail != nil || args?.followFile == true, args?.line != nil { return reject(OverlayHtmlError.tailWithLine) }
        if let tail = args?.tail, !(1...TextPage.maxTail).contains(tail) { return reject(OverlayHtmlError.tailRange) }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard TextPage.isEligible(file: url.path) else { return reject(OverlayHtmlError.textType) }
        return .page(.text(path: url.path, line: args?.line))
    }

    // a validated text request's log options: a tail alone shows it once, follow-file follows it
    private static func textLog(_ args: ControlArgs?) -> TextLog? {
        let follow = args?.followFile == true
        guard args?.tail != nil || follow else { return nil }
        return TextLog(tail: args?.tail ?? TextPage.defaultTail, follow: follow)
    }

    /// The extent is checked before the pane, so the same flags produce the same first error here and on
    /// `session.text`.
    private func dispatchSessionOverlayText(_ request: ControlRequest) -> ControlResponse {
        let all: Bool
        let lines: Int?
        switch parseBufferExtent(request.args) {
        case .rejected(let response): return response
        case .extent(let parsedAll, let parsedLines):
            all = parsedAll
            lines = parsedLines
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return actions.readSessionOverlayText(request.target, window: request.args?.window,
                                                  options: ControlSessionOverlayTextOptions(pane: pane,
                                                                                            all: all,
                                                                                            lines: lines))
        }
    }

    /// dispatchSessionOverlaySearch takes exactly one of a query and a `to` step.
    func dispatchSessionOverlaySearch(_ request: ControlRequest) async -> ControlResponse {
        let search: TextSearchRequest
        switch (request.args?.text, request.args?.to) {
        case (nil, nil):
            return ControlResponse(ok: false, error: OverlayHtmlError.searchRequest)
        case (.some, .some):
            return ControlResponse(ok: false, error: OverlayHtmlError.searchTextWithStep)
        case (let text?, nil):
            guard !text.isEmpty else { return ControlResponse(ok: false, error: "session.overlay.search: text must not be empty") }
            search = .query(text)
        case (nil, let to?):
            switch to {
            case "next": search = .next
            case "prev": search = .previous
            case "close": search = .close
            default: return ControlResponse(ok: false, error: "invalid overlay search direction: \(to)")
            }
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.searchSessionOverlay(request.target, window: request.args?.window, pane: pane, request: search)
        }
    }

    /// dispatchSessionOverlayFollow takes an optional mode, toggle when absent.
    func dispatchSessionOverlayFollow(_ request: ControlRequest) async -> ControlResponse {
        guard let mode = ControlToggleMode.parse(request.args?.mode) else {
            return ControlResponse(ok: false, error: "invalid overlay follow mode: \(request.args?.mode ?? "toggle")")
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.setSessionOverlayFollow(request.target, window: request.args?.window, pane: pane, mode: mode)
        }
    }

    func dispatchSessionOverlayPage(_ request: ControlRequest) async -> ControlResponse {
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.readSessionOverlayPage(request.target, window: request.args?.window, pane: pane,
                                                        visibleText: request.args?.visibleText ?? false)
        }
    }

    /// dispatchPageCall validates before the host resolves the page, and answers every failure with a code.
    func dispatchPageCall(_ request: ControlRequest) async -> ControlResponse {
        let call: PageCall
        switch PageCall.parse(request) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message, code: .invalidArgs)
        case .success(let parsed): call = parsed
        }
        switch await actions.callPage(call) {
        case .failure(let code, let message):
            return ControlResponse(ok: false, error: message, code: code)
        case .value(let value):
            guard value.isEncodable else {
                return ControlResponse(ok: false, error: OverlayCallError.invalidAnswer(call.method), code: .failed)
            }
            var result = ControlResult()
            result.value = value
            return ControlResponse(ok: true, result: result)
        }
    }

    /// dispatchSessionOverlayWrap takes an optional mode, toggle when absent.
    func dispatchSessionOverlayWrap(_ request: ControlRequest) async -> ControlResponse {
        guard let mode = ControlToggleMode.parse(request.args?.mode) else {
            return ControlResponse(ok: false, error: "invalid overlay wrap mode: \(request.args?.mode ?? "toggle")")
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.setSessionOverlayWrap(request.target, window: request.args?.window, pane: pane, mode: mode)
        }
    }

    /// dispatchSessionOverlayExpand takes an optional mode, toggle when absent.
    func dispatchSessionOverlayExpand(_ request: ControlRequest) async -> ControlResponse {
        guard let mode = ControlToggleMode.parse(request.args?.mode) else {
            return ControlResponse(ok: false, error: "invalid overlay expand mode: \(request.args?.mode ?? "toggle")")
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.setSessionOverlayExpand(request.target, window: request.args?.window, pane: pane, mode: mode)
        }
    }

    /// dispatchSessionOverlayChanges takes a required `to` of next or prev.
    func dispatchSessionOverlayChanges(_ request: ControlRequest) async -> ControlResponse {
        let forward: Bool
        switch request.args?.to {
        case "next": forward = true
        case "prev": forward = false
        case nil: return ControlResponse(ok: false, error: "session.overlay.changes requires to next or prev")
        case let to?: return ControlResponse(ok: false, error: "invalid overlay changes direction: \(to)")
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.stepSessionOverlayChanges(request.target, window: request.args?.window, pane: pane,
                                                           forward: forward)
        }
    }

    /// dispatchSessionOverlayFiles takes a required `to`, a file's number from 1 or its path as the page shows it.
    func dispatchSessionOverlayFiles(_ request: ControlRequest) async -> ControlResponse {
        guard let to = request.args?.to, !to.isEmpty else {
            return ControlResponse(ok: false, error: "session.overlay.files requires to, a file number or path")
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.goSessionOverlayFiles(request.target, window: request.args?.window, pane: pane, to: to)
        }
    }

    /// dispatchSessionOverlayOpenFile takes a required `path`, relative to the folder the page shows.
    func dispatchSessionOverlayOpenFile(_ request: ControlRequest) async -> ControlResponse {
        guard let path = request.args?.path, !path.isEmpty, !path.hasPrefix("/") else {
            return ControlResponse(ok: false, error: "session.overlay.open.file requires path, relative to the folder shown")
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.openSessionOverlayFile(request.target, window: request.args?.window, pane: pane, path: path)
        }
    }

    /// dispatchSessionOverlayDiff takes an optional mode, toggle when absent.
    func dispatchSessionOverlayDiff(_ request: ControlRequest) async -> ControlResponse {
        guard let mode = ControlToggleMode.parse(request.args?.mode) else {
            return ControlResponse(ok: false, error: "invalid overlay diff mode: \(request.args?.mode ?? "toggle")")
        }
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let pane):
            return await actions.setSessionOverlayDiff(request.target, window: request.args?.window, pane: pane, mode: mode)
        }
    }
}
