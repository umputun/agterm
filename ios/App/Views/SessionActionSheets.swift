import agtermCore
import SwiftUI

struct NewSessionSheet: View {
    let catalogs: [HostSessions.Catalog]
    let create: (SessionAction, UUID?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var window: UUID?

    private var shown: [HostSessions.Catalog] { catalogs.filter { $0.fresh && $0.snapshot != nil } }
    /// refused is the Mac serving none of the windows it lists.
    private var refused: Bool { !catalogs.isEmpty && catalogs.allSatisfy { $0.refusal != nil } }
    /// gone is a picked window the Mac closed since; the user picks again rather than the session going elsewhere.
    private var gone: Bool { window != nil && !catalogs.contains { $0.window == window } }
    private var picked: UUID? { gone ? nil : window ?? shown.first?.window }
    /// destination is the window a new workspace goes to, nil until its catalog is current: a Mac lists windows before
    /// their catalogs arrive, and a reconnect reloads them one by one.
    private var destination: HostSessions.Catalog? { shown.first { $0.window == picked } }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                if refused {
                    ForEach(catalogs, id: \.window) { catalog in
                        Section {
                            Text(catalog.refusal ?? "").foregroundStyle(.secondary)
                        } header: {
                            if catalogs.count > 1 { Text(catalog.name ?? "") }
                        }
                    }
                } else if shown.isEmpty {
                    ProgressView("Loading workspaces…").frame(maxWidth: .infinity)
                }
                ForEach(shown, id: \.window) { catalog in
                    Section {
                        ForEach(workspaces(catalog)) { workspace in
                            Button { pick(.new(workspace: workspace.id), catalog.window) } label: { row(workspace) }
                                .accessibilityIdentifier("new-session-workspace-\(workspace.name)")
                        }
                    } header: {
                        if catalogs.count > 1 { Text(catalog.name ?? "") }
                    }
                }
                Section("New workspace") {
                    if catalogs.count > 1 || gone {
                        Picker("Window", selection: Binding(get: { picked }, set: { window = $0 })) {
                            if picked == nil { Text("Choose a window").tag(UUID?.none) }
                            ForEach(catalogs, id: \.window) { Text($0.name ?? "").tag($0.window) }
                        }
                    }
                    TextField("Workspace name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(createNamed)
                        .accessibilityIdentifier("new-session-workspace-name")
                    Button("Create Session", action: createNamed)
                        .disabled(trimmed.isEmpty || destination == nil)
                        .accessibilityIdentifier("new-session-create")
                }
            }
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func workspaces(_ catalog: HostSessions.Catalog) -> [SessionList.Workspace] {
        catalog.snapshot.map { SessionList.build($0, window: catalog.window, now: .now).workspaces } ?? []
    }

    private func row(_ workspace: SessionList.Workspace) -> some View {
        HStack(spacing: 8) {
            TintedIcon(symbol: workspace.root ? "terminal" : "square.grid.2x2", tint: workspace.tint)
            Text(workspace.root ? ControlWorkspaceNode.rootLabel : workspace.name)
                .foregroundStyle(TintedIcon.color(workspace.tint, part: .name) ?? Color(uiColor: .label))
        }
    }

    private func createNamed() {
        guard !trimmed.isEmpty, let destination else { return }
        pick(.newWorkspace(trimmed), destination.window)
    }

    private func pick(_ action: SessionAction, _ window: UUID?) {
        dismiss()
        create(action, window)
    }
}

private struct CustomCommandsSheet: View {
    let host: String
    let load: () async -> Result<[String], HostSessions.CommandListFailure>
    let run: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var names: [String]?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                } else if let names, names.isEmpty {
                    ContentUnavailableView("No custom commands", systemImage: "command",
                                           description: Text("\(host)'s keymap defines none."))
                } else if let names {
                    ForEach(names, id: \.self) { name in
                        Button(name) {
                            dismiss()
                            run(name)
                        }
                        .accessibilityIdentifier("custom-command-\(name)")
                    }
                } else {
                    ProgressView("Loading…").frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Custom Commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task { await fill() }
        }
    }

    private func fill() async {
        switch await load() {
        case .success(let list): names = list
        case .failure(.refused(let error)): failure = error
        case .failure(.unanswered): failure = "\(host) did not answer. Try again in a moment."
        }
    }
}

struct CustomCommands: ViewModifier {
    @Binding var shown: Bool
    let sessions: HostSessions
    let id: UUID
    let window: UUID?
    let pane: UUID?
    let host: String
    @State private var outcome: String?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $shown) {
                CustomCommandsSheet(host: host, load: { await sessions.customCommands() }, run: run)
            }
            .alert(host, isPresented: Binding(get: { outcome != nil }, set: { if !$0 { outcome = nil } })) {
                Button("OK") {}
            } message: {
                Text(outcome ?? "")
            }
    }

    private func run(_ command: String) {
        guard let window else { return }
        Task {
            outcome = switch await sessions.runCommand(command, on: id, window: window, pane: pane) {
            case .refused(let error): error
            case .unanswered: "\(host) did not answer. \(command) may or may not have started."
            default: nil
            }
        }
    }
}

struct CustomCommandsButton: View {
    @Binding var shown: Bool

    var body: some View {
        Button("Custom Commands", systemImage: "ellipsis.circle") { shown = true }
            .accessibilityIdentifier("session-custom-commands")
    }
}
