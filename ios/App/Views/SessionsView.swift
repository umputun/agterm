import agtermCore
import SwiftUI

/// SessionsView is screens 2 and 3: one host's sessions, and the last list dimmed while the host is being reached
/// again.
struct SessionsView: View {
    let host: Host
    let link: HostLink
    let sessions: HostSessions
    let show: (HostSessions.Opened) -> Void
    @State private var asked: SessionList.Row?
    @AppStorage("sessionsShown") private var shown = Shown.all
    @AppStorage(KeepHostSize.key) private var keepHostSize = false
    @AppStorage(FlaggedNeedsYou.key) private var flaggedNeedsYou = false
    @AppStorage(ShowSidebarPanels.key) private var sidebarPanels = false
    @State private var query = ""
    @State private var creating = false
    /// reasked is a close the host refused because the group changed, asked again from the list: the row that asked
    /// first may have left a filtered list by then.
    @State private var reasked: HostSessions.Closing?
    @State private var renaming: SessionList.Row?
    @State private var newName = ""
    @State private var working: String?
    @State private var outcome: String?
    @State private var pending: Task<Void, Never>?
    @State private var snoozedFolded = true
    /// height is the list's, which caps the sidebar panel dock's page.
    @State private var height: CGFloat = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            list(narrowing: narrowing(at: timeline.date), now: timeline.date)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .disabled(working != nil || sessions.waking)
        .onDisappear {
            sessions.panels.release()
            sessions.stopReaching()
            pending?.cancel()
            pending = nil
            working = nil
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Name or context")
        .navigationTitle(host.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(host.name).font(.headline)
                    if link.state == .connected {
                        Text("connected over ssh").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Show", selection: $shown) {
                        Text("All sessions").tag(Shown.all)
                        Text("Flagged sessions").tag(Shown.flagged)
                        ForEach(Shown.spans, id: \.self) { Text("Busy or changed in the last \(Self.span($0.minutes ?? 0))").tag($0) }
                    }
                } label: {
                    Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityIdentifier("sessions-filter")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Session", systemImage: "plus") { creating = true }
                    .disabled(!acting)
                    .accessibilityIdentifier("sessions-new")
            }
        }
        .refreshable { sessions.reload() }
        .task(id: sessions.alert) { await route() }
        .sheet(item: $asked) { row in
            if let question = row.question {
                QuestionSheet(name: row.name, question: question, source: sessions.question(for: row.id, window: row.window),
                              answer: { await sessions.answerQuestion($0, pane: $1) },
                              openSession: { open(row.id, window: row.window, pane: question.pane) })
            }
        }
        .sheet(isPresented: $creating) {
            NewSessionSheet(catalogs: sessions.catalogs) { action, window in create(action, window: window) }
        }
        .confirmationDialog(reasked.map { "Close \($0.name) on \(host.name)?" } ?? "",
                            isPresented: Binding(get: { reasked != nil }, set: { if !$0 { reasked = nil } }),
                            titleVisibility: .visible, presenting: reasked) { group in
            Button("Terminate", role: .destructive) { close(group) }
            Button("Cancel", role: .cancel) {}
        } message: { group in
            Text(Self.closeMessage(group, host: host.name))
        }
        .alert("Rename \(renaming?.name ?? "")", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { row in
            TextField("Name", text: $newName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Rename") { rename(row, to: newName) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("An empty name restores the automatic one.")
        }
        .alert(host.name, isPresented: Binding(get: { failure != nil }, set: { if !$0 { (outcome, sessions.notice) = (nil, nil) } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
        .overlay {
            if let working = working ?? (sessions.waking ? "Unsnoozing…" : nil) {
                ProgressView(working)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("sessions-working")
            } else if loadingList {
                ProgressView("Loading sessions…")
            }
        }
    }

    private var failure: String? { outcome ?? sessions.notice }

    /// acting is whether the list can ask its host for a change: connected, serving and not already waiting on one.
    private var acting: Bool { link.state == .connected && sessions.availability == .serving && working == nil }

    static func closeMessage(_ group: HostSessions.Closing, host: String) -> String {
        let ends = "Terminate ends it on \(host)."
        guard !group.companions.isEmpty else { return ends }
        return ends + " Its companions close with it: " + group.companionNames.joined(separator: ", ") + "."
    }

    private var rowActions: RowActions {
        RowActions(host: host.name, offered: offered, act: act, group: { sessions.closing($0.id, window: $0.window) }, close: close,
                   snooze: snooze, unsnooze: unsnooze,
                   otherSize: keepHostSize ? ("Open at Phone Size", "arrow.down.right.and.arrow.up.left", { open($0, keeping: false) })
                       : ("Open at Current Size", "arrow.up.left.and.arrow.down.right", { open($0, keeping: true) }))
    }

    /// offered are the long-press actions for a row: a snoozed one's snooze actions, then a live one's host actions;
    /// Flag needs a host reporting flags, and Close one serving the checked close.
    private func offered(_ row: SessionList.Row) -> [RowAction] {
        guard acting, !row.stale else { return [] }
        var actions: [RowAction] = row.snooze == nil ? [] : [.snoozed]
        guard !row.ended else { return actions }
        actions += [.rename, .duplicate, .companion]
        if row.flagged != nil { actions.append(.flag) }
        if row.snooze == nil { actions.append(.snooze) }
        if sessions.servesClose(row.window) { actions.append(.close) }
        return actions
    }

    private func act(_ action: RowAction, _ row: SessionList.Row) {
        switch action {
        case .duplicate:
            guard let cwd = sessions.cwd(of: row.id, window: row.window) else { return outcome = "\(row.name) is no longer listed." }
            create(.duplicate(row.id, cwd: cwd), window: row.window)
        case .companion:
            create(.companion(row.id), window: row.window)
        case .close:
            outcome = "The list is catching up with \(host.name). Try again in a moment."
        case .rename:
            newName = row.name
            renaming = row
        case .flag:
            flag(row, on: row.flagged != true)
        case .snoozed, .snooze:
            break
        }
    }

    private func close(_ group: HostSessions.Closing) {
        perform("Closing \(group.name)…", unanswered: "\(host.name) did not answer. \(group.name) may have closed: check the list.") {
            await sessions.close(group)
        }
    }

    private func snooze(_ row: SessionList.Row, preset: String?, wake: SnoozeWakeMode?) {
        let label = preset == nil ? "Changing wake mode…" : "Snoozing \(row.name)…"
        perform(label, unanswered: "\(host.name) did not answer. The snooze may have changed: check the list.") {
            await sessions.snooze(row.id, owner: row.snooze?.owner, window: row.window, preset: preset, wake: wake)
        }
    }

    private func unsnooze(_ row: SessionList.Row) {
        perform("Unsnoozing \(row.name)…", unanswered: "\(host.name) did not answer. \(row.name) may still be snoozed: check the list.") {
            await sessions.unsnooze(row.id, window: row.window)
        }
    }

    private func askWaking(_ row: SessionList.Row) {
        sessions.reach(row.id, window: row.window) { asked = row }
    }

    private func rename(_ row: SessionList.Row, to name: String) {
        perform("Renaming \(row.name)…", unanswered: "\(host.name) did not answer. \(row.name) may have been renamed: check the list.") {
            await sessions.rename(row.id, to: name, window: row.window)
        }
    }

    private func flag(_ row: SessionList.Row, on: Bool) {
        perform("\(on ? "Flagging" : "Unflagging") \(row.name)…",
                unanswered: "\(host.name) did not answer. The flag may have changed: check the list.") {
            await sessions.flag(row.id, on: on, window: row.window)
        }
    }

    private func create(_ action: SessionAction, window: UUID?) {
        perform("Creating session…", unanswered: "\(host.name) did not answer. The session may have been created: check the list.") {
            await sessions.create(action, window: window)
        }
    }

    /// perform runs one host action with `label` shown, never resending it. Leaving the list cancels what it would do
    /// next, so a late reply cannot open a session over another one.
    private func perform(_ label: String, unanswered: String, _ action: @escaping () async -> HostSessions.Outcome) {
        working = label
        pending = Task {
            let result = await action()
            guard !Task.isCancelled else { return }
            working = nil
            pending = nil
            switch result {
            case .done: break
            case .created(let id, let window): open(id, window: window, pane: nil)
            case .notYet: outcome = "Session created, but not yet available on this phone."
            case .createdSnoozed: outcome = "Session created. It shares its parent's snooze."
            case .changed(let group): reasked = group
            case .refused(let error): outcome = error
            case .unanswered: outcome = unanswered
            }
        }
    }

    /// route takes a tapped alert to its question sheet or its session once the catalog is fresh.
    private func route() async {
        guard let alert = sessions.alert else { return }
        let target = await sessions.target(of: alert)
        guard sessions.alert == alert else { return }
        sessions.alert = nil
        guard !Task.isCancelled else { return }
        switch target {
        case .question(let row): sessions.reach(row.id, window: row.window) { asked = row }
        case .session:
            guard let kind = sessions.kind else { return }
            open(alert.session, window: alert.catalogWindow(kind), pane: alert.pane)
        case .list: break
        }
    }

    enum Shown: String {
        case all, flagged
        case recent5 = "5", recent15 = "15", recent60 = "60"

        static let spans: [Shown] = [.recent5, .recent15, .recent60]

        var minutes: Int? { Int(rawValue) }
    }

    private var within: Int? { shown.minutes }

    static func span(_ minutes: Int) -> String {
        minutes == 60 ? "hour" : "\(minutes) minutes"
    }

    /// a span on a host whose catalogs do not say when statuses changed lists everything.
    private var filtering: Bool { shown == .flagged || (within != nil && sessions.reportsChangeTimes == true) }

    /// narrowing is what the workspace lists are narrowed to at `now`, nil while they show everything.
    private func narrowing(at now: Date) -> SessionList.Narrowing? {
        let cutoff = filtering ? within.map { now.addingTimeInterval(-Double($0) * 60) } : nil
        let flagged = shown == .flagged
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cutoff != nil || flagged || !query.isEmpty else { return nil }
        return SessionList.Narrowing(cutoff: cutoff, flagged: flagged, query: query)
    }

    private func list(narrowing: SessionList.Narrowing?, now: Date) -> some View {
        let snoozed = narrowing.map { sessions.snoozed.filter($0.keeps) } ?? sessions.snoozed
        let waiting = sessions.waiting
        let needsYou = shown == .flagged && flaggedNeedsYou ? waiting.filter { $0.flagged == true } : waiting
        return List {
            if let banner {
                Section {
                    Label(banner, systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.black)
                        .listRowBackground(Color.orange)
                        .accessibilityIdentifier("sessions-reconnecting")
                    if link.failure != nil { retry }
                }
            }
            if sessions.availability == .serving, !needsYou.isEmpty {
                NeedsYou(rows: needsYou, actions: rowActions, open: open, ask: askWaking)
                    .disabled(link.state != .connected)
            }
            if case .stopped(let reason) = link.state {
                Section {
                    Text(Self.stopped(reason, host: host.name)).foregroundStyle(.secondary)
                    if Self.retryable(reason) {
                        Button("Try again") { link.retry() }
                    }
                }
                .accessibilityIdentifier("sessions-stopped")
            }
            if let within, sessions.availability == .serving {
                Section {
                    if sessions.reportsChangeTimes != false {
                        HStack {
                            Label("Busy or changed in the last \(Self.span(within))", systemImage: "clock")
                            Spacer()
                            Button("Show all") { shown = .all }
                        }
                    } else {
                        Text("\(host.name) does not say when its sessions changed. Update agterm there to filter by time.")
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("sessions-filter-line")
            }
            if shown == .flagged, sessions.availability == .serving {
                Section {
                    HStack {
                        Label {
                            Text("Flagged sessions")
                            if waiting.count > needsYou.count {
                                Text("\(waiting.count - needsYou.count) hidden from NEEDS YOU").font(.caption).foregroundStyle(.orange)
                            }
                        } icon: {
                            Image(systemName: "flag")
                        }
                        Spacer()
                        Button("Show all") { shown = .all }
                    }
                }
                .accessibilityIdentifier("sessions-filter-line")
            }
            content(narrowing: narrowing, now: now, snoozed: !snoozed.isEmpty)
            if sessions.availability == .serving, !snoozed.isEmpty {
                SnoozedSection(rows: snoozed, folded: narrowing == nil && snoozedFolded, foldable: narrowing == nil, now: now,
                               actions: rowActions, open: open, ask: askWaking) { snoozedFolded.toggle() }
                    .disabled(link.state != .connected)
            }
        }
        .listSectionSpacing(.compact)
        // a list with no rows draws a white background instead of the grouped one
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) { dock }
        // after layout, since the page it loads changes the view; a list that left first cancels it
        .task(id: shownTab(in: panelTabs)?.window) {
            guard !Task.isCancelled else { return }
            sessions.panels.show(shownTab(in: panelTabs)?.window)
        }
    }

    /// panelTabs are the Mac windows' sidebar panels, in the Mac's window order, while the setting is on and the Mac
    /// serves the list; a window whose catalog it refuses has none, since no panel of it would load.
    private var panelTabs: [SidebarPanelDock.Tab] {
        guard sidebarPanels else { return [] }
        guard sessions.availability == .waiting || sessions.availability == .serving else { return [] }
        return sessions.catalogs.compactMap { catalog in
            guard catalog.refusal == nil, let window = catalog.window, let panel = catalog.snapshot?.panel else { return nil }
            return .init(window: window, name: catalog.name ?? panel.title, panel: panel)
        }
    }

    /// shownTab is the chosen window's panel, or the first while it has none; a chosen window whose first catalog has
    /// yet to arrive shows none, so no other panel's page runs meanwhile.
    private func shownTab(in tabs: [SidebarPanelDock.Tab]) -> SidebarPanelDock.Tab? {
        guard let chosen = sessions.panels.chosen else { return tabs.first }
        if let tab = tabs.first(where: { $0.window == chosen }) { return tab }
        let pending = sessions.catalogs.contains { $0.window == chosen && $0.snapshot == nil && $0.refusal == nil }
        return pending ? nil : tabs.first
    }

    @ViewBuilder private var dock: some View {
        let tabs = panelTabs
        if let shown = shownTab(in: tabs) {
            SidebarPanelDock(tabs: tabs, shown: shown, named: sessions.catalogs.count > 1, page: sessions.panels.page(for: shown.window),
                             maxHeight: height * SidebarPanelDock.maxShare, folded: sessions.panels.folded, acting: acting,
                             choose: { sessions.panels.choose($0) }, toggle: { sessions.panels.toggleFold() },
                             command: { verb in
                                 perform(verb == "close" ? "Closing panel…" : "Reloading panel…",
                                         unanswered: "\(host.name) did not answer. Check the panel on the Mac.") {
                                     await sessions.panelCommand(verb, window: shown.window, page: shown.panel.page)
                                 }
                             })
        }
    }

    /// retry sits under the last failure, which stays up while the next attempt runs.
    @ViewBuilder private var retry: some View {
        if link.dialing {
            HStack(spacing: 8) {
                ProgressView()
                Text("Trying to reach \(host.name)…").foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("sessions-dialing")
        } else {
            Button("Try again") { link.retry() }
        }
    }

    private func open(_ row: SessionList.Row) {
        open(row, keeping: nil)
    }

    private func open(_ row: SessionList.Row, keeping: Bool?) {
        open(row.id, window: row.window, pane: row.question?.pane, keeping: keeping)
    }

    private func open(_ id: UUID, window: UUID?, pane: UUID?, keeping: Bool? = nil) {
        asked = nil
        sessions.reach(id, window: window) {
            if let opened = sessions.open(id, window: window, pane: pane, keeping: keeping) { show(opened) }
        }
    }

    /// banner gives the link's failure while it is down and the session list's while it is up; a stopped link, or a
    /// refusal while connected, gets none.
    private var banner: String? {
        if case .stopped = link.state { return nil }
        let up = link.state == .connected
        if up, case .cannotServe = sessions.availability { return nil }
        let catching = sessions.catalogs.contains { $0.snapshot != nil && $0.refusal == nil && !$0.fresh }
        guard catching || (!sessions.current && !sessions.catalogs.isEmpty) else {
            if up { return sessions.dropped.map { "Cannot load \(host.name)'s sessions: \(Self.listStopped($0))." } }
            return link.failure.map { "Cannot reach \(host.name): \($0)." }
        }
        if up { return "Catching up with \(host.name)…" + (sessions.dropped.map { " Last try: \(Self.listStopped($0))." } ?? "") }
        return "Reconnecting… sessions keep running on \(host.name)." + (link.failure.map { " Last try: \($0)." } ?? "")
    }

    /// listStopped words a session-list stream's end; "closed" is a stream that ended without an exit status.
    static func listStopped(_ reason: String) -> String {
        reason == "closed" ? "the session list stopped" : "the session list stopped (\(reason))"
    }

    static func stopped(_ reason: LinkError, host: String) -> String {
        switch reason {
        case .hostKeyChanged: "\(host)'s identity changed. Open it from the hosts list to see what changed."
        case .keyRefused: "\(host) refused this iPhone's key."
        case .presenceNeeded: "Locked. Unlock to see \(host)'s sessions."
        default: "The connection to \(host) stopped."
        }
    }

    /// retryable is a stop a redial can clear; a changed host key needs the user's decision on the hosts list.
    static func retryable(_ reason: LinkError) -> Bool {
        if case .hostKeyChanged = reason { return false }
        return true
    }

    /// loading is false once the link stopped or a dial failed, which the list already says.
    private var loading: Bool {
        if case .stopped = link.state { return false }
        return link.failure == nil
    }

    /// loadingList is a list with nothing to show yet: no catalog, or an only one still loading.
    private var loadingList: Bool {
        guard loading, sessions.availability == .waiting || sessions.availability == .serving else { return false }
        let catalogs = sessions.catalogs
        return catalogs.count < 2 && catalogs.allSatisfy { $0.snapshot == nil && $0.refusal == nil }
    }

    /// content is every catalog's tree; `snoozed` says the Snoozed section below has rows, so the list is not empty.
    @ViewBuilder private func content(narrowing: SessionList.Narrowing?, now: Date, snoozed: Bool) -> some View {
        switch sessions.availability {
        case .cannotServe(let reason):
            Section { Text(reason).foregroundStyle(.secondary) }
        case .unanswered(let why):
            Section { Text(verbatim: "\(host.name) did not say what it serves: \(why). Pull to try again.").foregroundStyle(.secondary) }
        case .noOpenWindows:
            ContentUnavailableView("No open windows", systemImage: "macwindow",
                                   description: Text("Open a window on \(host.name) to see its sessions here."))
        case .waiting, .serving:
            let catalogs = sessions.catalogs
            let shown = narrowing.map { narrowing in catalogs.filter { shows($0, narrowing, now: now) } } ?? catalogs
            if let narrowing, shown.isEmpty, !snoozed, !catalogs.isEmpty {
                if narrowing.query.isEmpty {
                    Section {
                        Text(narrowing.flagged ? "No flagged sessions." : "Nothing busy or changed in the last \(Self.span(within ?? 0)).")
                            .foregroundStyle(.secondary)
                    }
                        .accessibilityIdentifier("sessions-filter-empty")
                } else {
                    ContentUnavailableView.search(text: narrowing.query)
                }
            }
            ForEach(shown, id: \.window) { catalog in
                if catalogs.count > 1, let window = catalog.window {
                    let folded = narrowing == nil && sessions.foldedWindows.contains(window)
                    let heading = WindowHeader(catalog: catalog, folded: folded, foldable: narrowing == nil, now: now) {
                        sessions.toggleWindowFold(window)
                    }
                    if folded || catalog.refusal != nil || catalog.snapshot == nil {
                        Section {} header: { heading }
                        if !folded { block(catalog, narrowing: narrowing, heading: nil, now: now) }
                    } else {
                        block(catalog, narrowing: narrowing, heading: heading, now: now)
                    }
                } else {
                    block(catalog, narrowing: narrowing, heading: nil, now: now)
                }
            }
        }
    }

    /// shows is a catalog holding a session `narrowing` keeps; one not current shows anyway, since it cannot tell.
    private func shows(_ catalog: HostSessions.Catalog, _ narrowing: SessionList.Narrowing, now: Date) -> Bool {
        guard catalog.fresh, catalog.refusal == nil, let snapshot = catalog.snapshot else { return true }
        return !SessionList.build(snapshot, now: now).narrowed(by: narrowing).workspaces.isEmpty
    }

    /// block is one catalog's sessions, those `narrowing` keeps when set, or why it has none to show; `heading` is the
    /// window's, set to sit on the catalog's first section.
    @ViewBuilder private func block(_ catalog: HostSessions.Catalog, narrowing: SessionList.Narrowing?,
                                    heading: WindowHeader?, now: Date) -> some View {
        if let refusal = catalog.refusal {
            Section { Text(refusal).foregroundStyle(.secondary) }
                .accessibilityIdentifier("sessions-refusal")
        }
        if let snapshot = catalog.snapshot {
            let built = SessionList.build(snapshot, window: catalog.window, now: now)
            SessionTree(list: narrowing.map { built.narrowed(by: $0) } ?? built, window: catalog.window, narrowing: narrowing,
                        heading: heading, live: catalog.fresh && link.state == .connected,
                        sessions: sessions, actions: rowActions, open: open, ask: askWaking)
        } else if catalog.refusal == nil, loading, !loadingList {
            Section { ProgressView("Loading \(catalog.name ?? "sessions")…").frame(maxWidth: .infinity) }
        }
    }
}

/// WindowHeader heads one Mac window's workspaces when the Mac has more than one, with the worst status they hold.
private struct WindowHeader: View {
    let catalog: HostSessions.Catalog
    let folded: Bool
    let foldable: Bool
    let now: Date
    let toggle: () -> Void

    var body: some View {
        Group {
            if foldable {
                Button(action: toggle) { label }.buttonStyle(.plain)
            } else {
                label
            }
        }
        .textCase(nil)
        .padding(.top, 20)
        .accessibilityIdentifier("sessions-window-\(catalog.name ?? "")")
    }

    private var label: some View {
        HStack(spacing: 8) {
            Text(catalog.name ?? "").font(.title3.bold()).foregroundStyle(Color(uiColor: .label)).lineLimit(1)
            if catalog.fresh, let worst = catalog.snapshot.flatMap({ SessionList.worst($0, now: now) }) { StatusMark(status: worst) }
            Spacer(minLength: 0)
            if foldable { FoldChevron(folded: folded) }
        }
        .contentShape(Rectangle())
    }
}

/// FoldChevron is a header's fold mark, at the trailing end as iOS draws a collapsible section.
struct FoldChevron: View {
    let folded: Bool

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(folded ? -90 : 0))
    }
}

/// NeedsYou lists the sessions waiting on the user across every window, each acting on its own window.
private struct NeedsYou: View {
    let rows: [SessionList.Row]
    let actions: RowActions
    let open: (SessionList.Row) -> Void
    let ask: (SessionList.Row) -> Void

    var body: some View {
        Section {
            ForEach(rows) { SessionRow(row: $0, actions: actions, open: open, ask: ask) }
        } header: {
            Text("NEEDS YOU").foregroundStyle(.orange)
        }
        .listRowBackground(Color.orange.opacity(0.15))
    }
}

/// SnoozedSection lists the snoozed sessions of every window, soonest return first, folded until opened; a narrowed
/// list shows it open with the rows the narrowing keeps.
private struct SnoozedSection: View {
    let rows: [SessionList.Row]
    let folded: Bool
    let foldable: Bool
    let now: Date
    let actions: RowActions
    let open: (SessionList.Row) -> Void
    let ask: (SessionList.Row) -> Void
    let toggle: () -> Void

    var body: some View {
        Section {
            if !folded {
                ForEach(rows) { SessionRow(row: $0, now: now, actions: actions, open: open, ask: ask) }
            }
        } header: {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Label("Snoozed (\(rows.count))", systemImage: "moon.zzz")
                    Spacer(minLength: 0)
                    if foldable { FoldChevron(folded: folded) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!foldable)
            .accessibilityIdentifier("sessions-snoozed")
        }
    }
}

/// SessionTree lists one catalog's workspaces with their sessions; a narrowed tree shows every workspace open, each
/// recently changed row with when its status changed, and folds nothing. A window `heading` sits on the first section
/// shown and stays usable while a stale tree is dimmed.
private struct SessionTree: View {
    let list: SessionList
    let window: UUID?
    let narrowing: SessionList.Narrowing?
    let heading: WindowHeader?
    let live: Bool
    let sessions: HostSessions
    let actions: RowActions
    let open: (SessionList.Row) -> Void
    let ask: (SessionList.Row) -> Void

    /// shownSince is the cutoff for a row the narrowing kept itself; a parent kept only for its companion shows no time.
    private func shownSince(_ row: SessionList.Row) -> Date? {
        guard let narrowing, narrowing.keeps(row) else { return nil }
        return narrowing.cutoff
    }

    var body: some View {
        let lead = list.workspaces.first { !$0.root || !$0.rows.isEmpty }?.id
        if let heading, lead == nil {
            Section {} header: { heading }
        }
        ForEach(list.workspaces) { workspace in
            let folded = narrowing == nil && sessions.folded.contains(workspace.id)
            let top = workspace.id == lead ? heading : nil
            if workspace.root, let top {
                Section { rows(workspace) } header: { top }
            } else if workspace.root {
                Section { rows(workspace) }
            } else {
                Section {
                    if !folded { rows(workspace) }
                } header: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let top { top }
                        WorkspaceHeader(workspace: workspace, folded: folded, foldable: narrowing == nil && !workspace.rows.isEmpty) {
                            sessions.toggleFold(workspace.id, window: window)
                        }
                        .opacity(live ? 1 : 0.5)
                        .disabled(!live)
                    }
                }
            }
        }
    }

    private func rows(_ workspace: SessionList.Workspace) -> some View {
        ForEach(workspace.rows) { SessionRow(row: $0, cutoff: shownSince($0), plainIcon: narrowing?.flagged == true, live: live,
                                              actions: actions, open: open, ask: ask) }
            .opacity(live ? 1 : 0.5)
            .disabled(!live)
    }
}

private struct WorkspaceHeader: View {
    let workspace: SessionList.Workspace
    let folded: Bool
    let foldable: Bool
    let toggle: () -> Void

    var body: some View {
        Group {
            if foldable {
                Button(action: toggle) { label }.buttonStyle(.plain)
            } else {
                label
            }
        }
        .accessibilityIdentifier("sessions-workspace-\(workspace.name)")
    }

    private var label: some View {
        HStack(spacing: 6) {
            TintedIcon(symbol: "square.grid.2x2", tint: workspace.tint)
            Text(workspace.name).foregroundStyle(TintedIcon.color(workspace.tint, part: .name) ?? .secondary)
            Spacer(minLength: 0)
            if foldable { FoldChevron(folded: folded) }
        }
        .font(.footnote)
        .contentShape(Rectangle())
    }
}

private enum RowAction {
    /// snoozed is a snoozed row's Unsnooze, Snooze for and Wake Mode; snooze is an unsnoozed row's Snooze presets.
    case snoozed, rename, duplicate, companion, flag, snooze, close
}

private struct RowActions {
    let host: String
    let offered: (SessionList.Row) -> [RowAction]
    let act: (RowAction, SessionList.Row) -> Void
    /// group is the close a row confirms, nil while the catalog is catching up.
    let group: (SessionList.Row) -> HostSessions.Closing?
    let close: (HostSessions.Closing) -> Void
    let snooze: (SessionList.Row, _ preset: String?, _ wake: SnoozeWakeMode?) -> Void
    let unsnooze: (SessionList.Row) -> Void
    let otherSize: (title: String, symbol: String, open: (SessionList.Row) -> Void)
}

/// SessionRow opens its session on tap; a row holding an agent question opens the question instead, with Open on a
/// swipe, both in the long-press menu, each opening the pane the question was held for. A live row's long-press menu
/// also offers the host actions.
private struct SessionRow: View {
    let row: SessionList.Row
    /// cutoff is the recent filter's; a row changed since it shows when its status took its value.
    var cutoff: Date?
    /// plainIcon drops the flagged fill where every row is flagged, as the Mac's flagged layouts do.
    var plainIcon = false
    /// now is the Snoozed section's clock: set, the row says when it returns in place of its context and info lines.
    var now: Date?
    /// live is false in a dimmed tree, whose catalog is not current.
    var live = true
    let actions: RowActions
    let open: (SessionList.Row) -> Void
    let ask: (SessionList.Row) -> Void
    /// closing is confirmed on this row, so a session listed twice (Needs You and its workspace) asks where it was tapped.
    @State private var closing: HostSessions.Closing?

    var body: some View {
        content
            .confirmationDialog(closing.map { "Close \($0.name) on \(actions.host)?" } ?? "",
                                isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
                                titleVisibility: .visible, presenting: closing) { group in
                Button("Terminate", role: .destructive) { actions.close(group) }
                Button("Cancel", role: .cancel) {}
            } message: { group in
                Text(SessionsView.closeMessage(group, host: actions.host))
            }
    }

    @ViewBuilder private var content: some View {
        let offered = now == nil ? actions.offered(row) : actions.offered(row).filter { $0 == .snoozed }
        if row.question != nil, !row.stale {
            button
                .swipeActions(edge: .trailing) {
                    Button("Open", systemImage: "terminal") { open(row) }
                        .tint(.blue)
                        .accessibilityIdentifier("sessions-row-open-\(row.name)")
                }
                .contextMenu {
                    Button("Answer", systemImage: "questionmark.bubble") { ask(row) }
                    Button("Open Session", systemImage: "terminal") { open(row) }
                    otherSize
                    if !offered.isEmpty { Divider() }
                    menu(offered)
                }
        } else if sizable || !offered.isEmpty {
            button.contextMenu {
                otherSize
                if sizable, !offered.isEmpty { Divider() }
                menu(offered)
            }
        } else {
            button
        }
    }

    private var sizable: Bool { !row.page && !row.ended && !row.stale }

    @ViewBuilder private var otherSize: some View {
        if sizable {
            Button(actions.otherSize.title, systemImage: actions.otherSize.symbol) { actions.otherSize.open(row) }
        }
    }

    @ViewBuilder private func menu(_ offered: [RowAction]) -> some View {
        ForEach(offered, id: \.self) { action in
            switch action {
            case .snoozed:
                if let snooze = row.snooze {
                    let parent = snooze.owner != row.id
                    Button(SessionSnooze.unsnoozeTitle(wakesParent: snooze.wakesParent), systemImage: "sun.max") { actions.unsnooze(row) }
                    Menu(SessionSnooze.snoozeForTitle(editsParent: parent), systemImage: "moon.zzz") { presets }
                    Menu(SessionSnooze.wakeModeTitle(editsParent: parent), systemImage: "bell") {
                        Picker(SessionSnooze.wakeModeTitle(editsParent: parent),
                               selection: Binding(get: { snooze.mode }, set: { actions.snooze(row, nil, $0) })) {
                            ForEach(SnoozeWakeMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.inline)
                    }
                    if offered.count > 1 { Divider() }
                }
            case .snooze: Menu("Snooze", systemImage: "moon.zzz") { presets }
            case .rename: Button("Rename…", systemImage: "pencil") { actions.act(.rename, row) }
            case .duplicate: Button("Duplicate Session", systemImage: "plus.square.on.square") { actions.act(.duplicate, row) }
            case .companion: Button("New Companion", systemImage: "rectangle.badge.plus") { actions.act(.companion, row) }
            case .flag:
                Button(row.flagged == true ? "Unflag" : "Flag", systemImage: row.flagged == true ? "flag.slash" : "flag") { actions.act(.flag, row) }
            case .close:
                Button("Close Session…", systemImage: "xmark.square", role: .destructive) {
                    guard let group = actions.group(row) else { return actions.act(.close, row) }
                    closing = group
                }
            }
        }
    }

    private var presets: some View {
        ForEach(SessionSnooze.presets, id: \.name) { preset in
            Button(SessionSnooze.presetTitle(preset.name)) { actions.snooze(row, preset.name, nil) }
        }
    }

    private var button: some View {
        Button { row.question == nil ? open(row) : ask(row) } label: { label }
            .disabled(row.ended || row.stale)
            .opacity(row.stale ? 0.5 : 1)
            .accessibilityIdentifier("sessions-row-\(row.name)")
    }

    private var symbol: String {
        if row.page { return "list.bullet.rectangle" }
        return switch row.split {
        case .leftRight: "rectangle.split.2x1"
        case .topBottom: "rectangle.split.1x2"
        case nil: "terminal"
        }
    }

    private var title: some View {
        let name = row.parentName.map { "\($0) › \(row.name)" } ?? row.name
        return Text(([row.windowName, row.workspaceName].compactMap { $0 } + [name]).joined(separator: " · "))
            .foregroundStyle(row.ended ? Color(uiColor: .secondaryLabel) : TintedIcon.color(row.tint, part: .name) ?? Color(uiColor: .label))
    }

    private var label: some View {
        HStack(spacing: 8) {
            TintedIcon(symbol: row.flagged == true && !plainIcon ? "\(symbol).fill" : symbol, tint: row.tint)
            VStack(alignment: .leading, spacing: 2) {
                title
                if let now, let snooze = row.snooze {
                    Text("\(snooze.mode.summary) · \(SnoozeReturnTime(snooze.returns, now: now).backText)")
                        .font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel)).lineLimit(1)
                } else if let question = row.question {
                    Label(question.ask.title, systemImage: "questionmark.bubble")
                        .font(.caption).foregroundStyle(.orange).lineLimit(2)
                        .accessibilityIdentifier("sessions-row-question-\(row.name)")
                } else {
                    if let context = row.context {
                        Text(context).font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel)).lineLimit(1)
                    }
                    // the host clears an expired line, so one kept from before a lost connection may be long over
                    if let info = row.info, live, !row.stale { InfoLine(info: info) }
                }
            }
            Spacer(minLength: 0)
            if let cutoff, row.changed(since: cutoff), let changed = row.statusSince {
                Text(changed, format: .relative(presentation: .named))
                    .font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel)).lineLimit(1)
            }
            if let status = row.status, status.state != .idle {
                StatusMark(status: status)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 20)
        .foregroundStyle(.primary)
    }
}

/// TintedIcon is a sidebar row's icon as the Mac draws it, in the row's tint when the tint colors the icon.
struct TintedIcon: View {
    let symbol: String
    let tint: SidebarTint?

    var body: some View {
        Image(systemName: symbol)
            .font(.caption)
            .foregroundStyle(Self.color(tint, part: .icon) ?? .secondary)
            .frame(width: 18)
    }

    static func color(_ tint: SidebarTint?, part: TintPart) -> Color? {
        guard let tint, tint.shows(part) else { return nil }
        return CatalogColor.color(tint.color.rawValue)
    }
}
