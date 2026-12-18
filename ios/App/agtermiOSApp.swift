import SwiftUI
import UIKit
import UserNotifications

@main
struct AgtermiOSApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = HostsModel(store: HostStore.live())
    @Environment(\.scenePhase) private var phase
    @AppStorage(KeepAwake.key) private var keepAwake = false
    @AppStorage(PhoneLook.key) private var look = PhoneLook.system

    var body: some Scene {
        WindowGroup {
            HostsView(model: model)
                .modifier(SystemAppearanceSync())
                .onAppear { delegate.attach(model) }
        }
        .onChange(of: phase, initial: true) { _, phase in
            if phase == .active { SystemAppearance.shared.refresh() }
            model.scene(phase)
        }
        .onChange(of: keepAwake && phase == .active, initial: true) { _, awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .onChange(of: look) { SystemAppearance.shared.refresh() }
    }
}

/// AppDelegate receives what only UIKit delivers: taps on notifications, which must have a delegate before launch
/// ends or a tap that launched the app is lost.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private var model: HostsModel?
    private var tapped: PushAlert?
    private var token: Data?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// attach hands taps to the model, first the one that launched the app.
    func attach(_ model: HostsModel) {
        self.model = model
        if let token {
            self.token = nil
            model.received(token: token)
        }
        if let tapped {
            self.tapped = nil
            model.open(tapped)
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard let model else { return token = deviceToken }
        model.received(token: deviceToken)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let alert = PushAlert(response.notification.request.content.userInfo)
        done()
        guard let alert else { return }
        Task { @MainActor in
            guard let model else { return tapped = alert }
            model.open(alert)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        guard let alert = PushAlert(notification.request.content.userInfo), await model?.banners(alert) == false else {
            return [.banner, .list, .sound]
        }
        return []
    }
}
