import SwiftUI

@main
struct AgtermiOSApp: App {
    @State private var model = HostsModel(store: HostStore.live())
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            HostsView(model: model)
                .preferredColorScheme(.dark)
        }
        .onChange(of: phase, initial: true) { _, phase in model.scene(phase) }
    }
}
