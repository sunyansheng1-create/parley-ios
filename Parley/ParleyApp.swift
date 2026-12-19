import SwiftUI
import UserNotifications
import MatrixRustSDK

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    var onToken: ((String) -> Void)?
    var onError: ((String) -> Void)?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        MainActor.assumeIsolated { CallManager.shared.start() }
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
        onError?(error.localizedDescription)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // Looking at that very chat right now: no banner, no sound.
        let c = notification.request.content
        let rid = c.userInfo["room_id"] as? String
        let active = ActiveChat.roomId
        var why = ""
        if let active {
            if rid == active { why = "room_id" }
            else if !c.threadIdentifier.isEmpty && c.threadIdentifier == active { why = "thread" }
            else if ActiveChat.isDirect && !ActiveChat.title.isEmpty && c.title == ActiveChat.title { why = "title" }
        }
        // The notification extension could not resolve the sender (shows the generic text) while a chat
        // is open on screen: that is, in practice, the person we are talking to. Stay quiet.
        if why.isEmpty, active != nil, c.title == "Parley", c.body == "你有一条新消息" || c.body == "New message" { why = "generic" }
        let keys = c.userInfo.keys.compactMap { $0 as? String }.filter { $0 != "aps" }.sorted().joined(separator: ",")
        let log = "收到(keys=\(keys)) (\(c.title)) room_id=\(rid ?? "无") thread=\(c.threadIdentifier.isEmpty ? "无" : "有") 当前=\(active == nil ? "无" : "有") → \(why.isEmpty ? "显示" : "静音·" + why)"
        Config.sharedDefaults.set(log, forKey: "lastPresent")
        if !why.isEmpty { return [] }
        return [.banner, .sound, .badge]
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
    @StateObject private var call = CallManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(call)
                .preferredColorScheme(settings.scheme)
                .task {
                    delegate.onToken = { hex in
                        Task { @MainActor in model.setPushToken(hex) }
                    }
                    delegate.onError = { msg in
                        Task { @MainActor in model.setApnsError(msg) }
                    }
                    await model.bootstrap()
                }
                .onChange(of: scenePhase) { phase in
                    Task {
                        if phase == .active {
                            settings.refreshNight()
                            await model.resumeSync()
                            call.appBecameActive()
                            if model.phase == .loggedIn { await model.refreshPushRegistration(requestIfNeeded: true) }
                        } else if phase == .background {
                            await model.pauseSync()
                        }
                    }
                }
        }
    }
}
