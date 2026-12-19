import UserNotifications
import MatrixRustSDK

final class NotificationService: UNNotificationServiceExtension {
    private var handler: ((UNNotificationContent) -> Void)?
    private var best: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        handler = contentHandler
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        best = content
        Task {
            let result = await Self.enrich(content, userInfo: request.content.userInfo)
            contentHandler(result)
            handler = nil
        }
    }

    override func serviceExtensionTimeWillExpire() {
        if let h = handler, let c = best { h(c) }
        handler = nil
    }

    private static func enrich(_ content: UNMutableNotificationContent,
                               userInfo: [AnyHashable: Any]) async -> UNNotificationContent {
        let prefs = Config.sharedDefaults
        let showPreview = prefs.object(forKey: "showPreview") as? Bool ?? true
        let withSound = prefs.object(forKey: "notifySound") as? Bool ?? true
        content.title = "Parley"
        content.body = "你有一条新消息"
        content.sound = withSound ? UNNotificationSound(named: UNNotificationSoundName("chime.wav")) : nil
        guard let roomId = userInfo["room_id"] as? String,
              let eventId = userInfo["event_id"] as? String,
              let stored = SessionStore.load() else { return content }
        do {
            let client = try await ClientFactory.restore(holder: "nse",
                                                         stored: stored,
                                                         roomLoadSettings: .one(roomId: roomId),
                                                         constrained: true)
            let nc = try await client.notificationClient(processSetup: .multipleProcesses)
            let status = try await nc.getNotification(roomId: roomId, eventId: eventId)
            if case .event(let item) = status {
                let sender = item.senderInfo.displayName ?? "新消息"
                let isGroup = !(item.roomInfo.isDirect)
                var body = ""
                switch item.event {
                case .invite:
                    body = "邀请你加入聊天"
                case .timeline(let ev):
                    if let c = try? ev.content(), case .messageLike(let mc) = c {
                        switch mc {
                        case .roomMessage(let type, _):
                            switch type {
                            case .image: body = "[图片]"
                            case .file(let f): body = "[文件] \(f.filename)"
                            case .video: body = "[视频]"
                            case .audio: body = "[语音]"
                            case .text(let t): body = t.body
                            case .notice(let t): body = t.body
                            case .emote(let t): body = "* \(t.body)"
                            default: body = "[消息]"
                            }
                        case .roomEncrypted:
                            body = "加密消息"
                        case .rtcNotification, .callInvite:
                            body = "来电"
                        default:
                            body = "新消息"
                        }
                    }
                }
                if !showPreview { body = "发来一条新消息" }
                if isGroup {
                    content.title = item.roomInfo.displayName
                    content.body = "\(sender): \(body)"
                } else {
                    content.title = sender
                    content.body = body
                }
                content.threadIdentifier = roomId
                content.userInfo["room_id"] = roomId
            }
        } catch {
            // keep the generic content
        }
        return content
    }
}
