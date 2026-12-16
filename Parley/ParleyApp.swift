import SwiftUI
import UserNotifications
import MatrixRustSDK

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    var onToken: ((String) -> Void)?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        onToken?(hex)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("APNs registration failed: \(error)")
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        if let roomId = response.notification.request.content.userInfo["room_id"] as? String {
            await MainActor.run { NotificationCenter.default.post(name: .openRoom, object: roomId) }
        }
    }
}

extension Notification.Name {
    static let openRoom = Notification.Name("parley.openRoom")
}

@main
struct ParleyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task {
                    delegate.onToken = { hex in
                        Task { @MainActor in model.setPushToken(hex) }
                    }
                    await model.bootstrap()
                    await requestPush()
                }
                .onChange(of: scenePhase) { phase in
                    Task {
                        if phase == .active { await model.resumeSync() }
                        else if phase == .background { await model.pauseSync() }
                    }
                }
        }
    }

    private func requestPush() async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        if granted {
            await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
        }
    }
}
