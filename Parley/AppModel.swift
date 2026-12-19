import Foundation
import SwiftUI
import UIKit
import UserNotifications
import MatrixRustSDK

/// A contact (friend or search hit).
struct Person: Hashable {
    let userId: String
    let displayName: String?
    let avatarUrl: String?
    init(userId: String, displayName: String?, avatarUrl: String?) {
        self.userId = userId; self.displayName = displayName; self.avatarUrl = avatarUrl
    }
    init(_ p: UserProfile) { self.init(userId: p.userId, displayName: p.displayName, avatarUrl: p.avatarUrl) }
}

struct RoomSummary: Identifiable, Equatable {
    let id: String
    var name: String
    var avatarUrl: String?
    var lastMessage: String
    var timestamp: Date?
    var unread: Int
    var isDirect: Bool
    var isInvite: Bool
    var isFavourite = false
    var isMuted = false
    var heroIds: [String] = []

    static func == (l: RoomSummary, r: RoomSummary) -> Bool {
        l.id == r.id && l.name == r.name && l.avatarUrl == r.avatarUrl && l.lastMessage == r.lastMessage
            && l.timestamp == r.timestamp && l.unread == r.unread && l.isInvite == r.isInvite
            && l.isFavourite == r.isFavourite && l.isMuted == r.isMuted
    }
}

private final class RoomListListener: RoomListEntriesListener, @unchecked Sendable {
    let handler: @Sendable ([RoomListEntriesUpdate]) -> Void
    init(_ h: @escaping @Sendable ([RoomListEntriesUpdate]) -> Void) { handler = h }
    func onUpdate(roomEntriesUpdate: [RoomListEntriesUpdate]) { handler(roomEntriesUpdate) }
}

private final class SyncStateListener: SyncServiceStateObserver, @unchecked Sendable {
    let handler: @Sendable (SyncServiceState) -> Void
    init(_ h: @escaping @Sendable (SyncServiceState) -> Void) { handler = h }
    func onUpdate(state: SyncServiceState) { handler(state) }
}

@MainActor
final class AppModel: ObservableObject {
    enum Phase { case launching, loggedOut, loggedIn }

    @Published var phase: Phase = .launching
    @Published var isBusy = false
    @Published var loginError: String?
    @Published var rooms: [RoomSummary] = []
    @Published var syncState: String = ""
    @Published var userId: String = ""
    @Published var displayName: String = ""
    @Published var avatarUrl: String?
    @Published var pushStatus: String = ""
    @Published var ignored: [String] = []

    private(set) var client: Client?
    private var syncService: SyncService?
    private var roomObjects: [Room] = []
    private var entriesResult: RoomListEntriesWithDynamicAdaptersResult?
    private var entriesHandle: TaskHandle?
    private var syncStateHandle: TaskHandle?
    private var pendingPushToken: String?
    private var refreshTask: Task<Void, Never>?
    private var autoJoined = Set<String>()
    @Published var pushToken: String = ""
    @Published var notificationAuth: String = "未知"
    @Published var apnsError: String = ""

    // MARK: - Lifecycle

    func bootstrap() async {
        guard phase == .launching else { return }
        guard let stored = SessionStore.load() else {
            phase = .loggedOut
            return
        }
        do {
            let c = try await ClientFactory.restore(holder: "main", stored: stored)
            await attach(client: c)
        } catch {
            loginError = "恢复登录失败：\(error.localizedDescription)"
            phase = .loggedOut
        }
    }

    func login(username: String, password: String) async {
        guard !isBusy else { return }
        isBusy = true
        loginError = nil
        defer { isBusy = false }
        await performLogin(username: username, password: password)
    }

    /// In-app sign-up: create the account over the plain Matrix API, then log in with it.
    func register(username: String, password: String) async {
        guard !isBusy else { return }
        isBusy = true
        loginError = nil
        defer { isBusy = false }
        let name = username.trimmingCharacters(in: .whitespaces).lowercased()
        do {
            try await AppModel.registerAccount(username: name, password: password)
        } catch {
            loginError = error.localizedDescription
            return
        }
        await performLogin(username: name, password: password)
        if phase == .loggedIn {
            try? await client?.setDisplayName(name: name)
            displayName = name
        }
    }

    nonisolated private static func registerAccount(username: String, password: String) async throws {
        struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }
        let url = URL(string: Config.homeserver + "/_matrix/client/v3/register")!
        func post(_ body: [String: Any]) async throws -> (Int, [String: Any]) {
            var r = URLRequest(url: url)
            r.httpMethod = "POST"
            r.timeoutInterval = 40
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return (code, obj)
        }
        func explain(_ o: [String: Any], _ code: Int) -> String {
            switch o["errcode"] as? String {
            case "M_USER_IN_USE": return "这个用户名已经被占用了，换一个试试"
            case "M_INVALID_USERNAME": return "用户名只能包含小写字母、数字和 . _ -"
            case "M_WEAK_PASSWORD": return "密码太简单，请至少 8 位并包含字母和数字"
            case "M_FORBIDDEN": return "当前不开放注册"
            default: return "注册失败（\(code)）：\((o["error"] as? String) ?? "请稍后重试")"
            }
        }
        var body: [String: Any] = ["username": username, "password": password,
                                   "inhibit_login": true, "initial_device_display_name": "Parley iOS"]
        let (c1, o1) = try await post(body)
        if c1 == 200 { return }
        guard c1 == 401, let session = o1["session"] as? String else { throw Failure(message: explain(o1, c1)) }
        body["auth"] = ["type": "m.login.registration_token", "token": Config.registrationToken, "session": session]
        let (c2, o2) = try await post(body)
        if c2 == 200 { return }
        throw Failure(message: explain(o2, c2))
    }

    private func performLogin(username: String, password: String) async {
        do {
            SessionStore.clear()
            let passphrase = UUID().uuidString + UUID().uuidString
            let c = try await ClientFactory.builder(holder: "main", passphrase: passphrase)
                .homeserverUrl(url: Config.homeserver)
                .build()
            try await c.login(username: username.trimmingCharacters(in: .whitespaces),
                              password: password,
                              initialDeviceName: "Parley iOS",
                              deviceId: nil)
            let session = try c.session()
            SessionStore.save(StoredSession(session: session, passphrase: passphrase))
            await attach(client: c)
        } catch {
            loginError = "登录失败：\(error.localizedDescription)"
            SessionStore.clear()
        }
    }

    func logout() async {
        CallManager.shared.onLogout()
        refreshTask?.cancel()
        await syncService?.stop()
        syncService = nil
        entriesHandle = nil
        entriesResult = nil
        syncStateHandle = nil
        roomObjects = []
        rooms = []
        if let c = client {
            try? await c.logout()
        }
        client = nil
        SessionStore.clear()
        ActiveChat.roomId = nil
        Task { try? await UNUserNotificationCenter.current().setBadgeCount(0) }   // no stale badge after sign-out
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        phase = .loggedOut
    }

    private func attach(client c: Client) async {
        client = c
        userId = (try? c.userId()) ?? ""
        displayName = (try? await c.displayName()) ?? userId
        avatarUrl = (try? await c.avatarUrl()) ?? nil
        phase = .loggedIn
        CallManager.shared.onLogin()
        await startSync()
        await refreshPushRegistration(requestIfNeeded: true)
    }

    // MARK: - Sync

    private func startSync() async {
        guard let c = client else { return }
        do {
            let service = try await c.syncService().finish()
            syncService = service
            syncStateHandle = service.state(listener: SyncStateListener { [weak self] state in
                Task { @MainActor in self?.syncState = "\(state)" }
            })
            let list = try await service.roomListService().allRooms()
            let result = list.entriesWithDynamicAdapters(pageSize: 200, listener: RoomListListener { [weak self] updates in
                Task { @MainActor in self?.apply(updates) }
            })
            entriesResult = result
            entriesHandle = result.entriesStream()
            _ = result.controller().setFilter(kind: .all(filters: [.nonLeft, .nonSpace]))
            await service.start()
        } catch {
            syncState = "同步失败：\(error.localizedDescription)"
        }
    }

    func resumeSync() async {
        guard phase == .loggedIn else { return }
        await syncService?.start()
    }

    func pauseSync() async {
        await syncService?.stop()
    }

    private func apply(_ updates: [RoomListEntriesUpdate]) {
        for u in updates {
            switch u {
            case .append(let values): roomObjects.append(contentsOf: values)
            case .clear: roomObjects.removeAll()
            case .pushFront(let v): roomObjects.insert(v, at: 0)
            case .pushBack(let v): roomObjects.append(v)
            case .popFront: if !roomObjects.isEmpty { roomObjects.removeFirst() }
            case .popBack: if !roomObjects.isEmpty { roomObjects.removeLast() }
            case .insert(let i, let v): roomObjects.insert(v, at: min(Int(i), roomObjects.count))
            case .set(let i, let v): if Int(i) < roomObjects.count { roomObjects[Int(i)] = v }
            case .remove(let i): if Int(i) < roomObjects.count { roomObjects.remove(at: Int(i)) }
            case .truncate(let n): if Int(n) < roomObjects.count { roomObjects.removeLast(roomObjects.count - Int(n)) }
            case .reset(let values): roomObjects = values
            }
        }
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        let snapshot = roomObjects
        refreshTask = Task { [weak self] in
            var out: [RoomSummary] = []
            for room in snapshot {
                if Task.isCancelled { return }
                if let s = await AppModel.summary(of: room) { out.append(s) }
            }
            out.sort {
                if $0.isFavourite != $1.isFavourite { return $0.isFavourite }
                return ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast)
            }
            if Task.isCancelled { return }
            await MainActor.run { self?.rooms = out }
            // One-to-one invites are accepted automatically, like adding a friend.
            guard let self else { return }
            for r in out where r.isInvite && r.isDirect {
                let first = await MainActor.run { self.autoJoined.insert(r.id).inserted }
                if first, let room = snapshot.first(where: { $0.id() == r.id }) { try? await room.join() }
            }
        }
    }

    nonisolated private static func summary(of room: Room) async -> RoomSummary? {
        guard let info = try? await room.roomInfo() else { return nil }
        var last = ""
        var ts: Date?
        let latest = await room.latestEvent()
        switch latest {
        case .remote(let timestamp, _, _, _, let content):
            last = describe(content: content)
            ts = Date(timeIntervalSince1970: Double(timestamp) / 1000)
        case .local(let timestamp, _, _, let content, _):
            last = describe(content: content)
            ts = Date(timeIntervalSince1970: Double(timestamp) / 1000)
        case .remoteInvite:
            last = "邀请你加入"
        case .none:
            break
        }
        let invited = info.membership == .invited
        return RoomSummary(id: info.id,
                           name: info.displayName ?? info.rawName ?? info.id,
                           avatarUrl: info.avatarUrl,
                           lastMessage: last,
                           timestamp: ts,
                           unread: Int(info.numUnreadMessages),
                           isDirect: info.isDirect,
                           isInvite: invited,
                           isFavourite: info.isFavourite,
                           isMuted: info.cachedUserDefinedNotificationMode == .mute,
                           heroIds: info.heroes.map(\.userId))
    }

    func room(id: String) -> Room? {
        roomObjects.first { $0.id() == id } ?? (try? client?.getRoom(roomId: id)) ?? nil
    }

    // MARK: - Chat creation

    func openDirectChat(with userId: String) async throws -> String {
        guard let c = client else { throw AppError.notLoggedIn }
        // Reuse an existing plain-text DM, but never an old end-to-end encrypted one (it shows
        // "unable to decrypt" for anything this device did not receive keys for).
        for existing in (try? c.getDmRooms(userId: userId)) ?? [] {
            if !(await existing.isEncrypted()) { return existing.id() }
        }
        let params = CreateRoomParameters(name: nil,
                                          topic: nil,
                                          isEncrypted: false,
                                          isDirect: true,
                                          visibility: .private,
                                          preset: .trustedPrivateChat,
                                          invite: [userId])
        let roomId = try await c.createRoom(request: params)
        _ = try? await c.awaitRoomRemoteEcho(roomId: roomId)
        return roomId
    }

    func createGroup(name: String, members: [String]) async throws -> String {
        guard let c = client else { throw AppError.notLoggedIn }
        let params = CreateRoomParameters(name: name,
                                          topic: nil,
                                          isEncrypted: false,
                                          isDirect: false,
                                          visibility: .private,
                                          preset: .privateChat,
                                          invite: members)
        let roomId = try await c.createRoom(request: params)
        _ = try? await c.awaitRoomRemoteEcho(roomId: roomId)
        return roomId
    }

    func setFavourite(roomId: String, favourite: Bool) async {
        guard let r = room(id: roomId) else { return }
        try? await r.setIsFavourite(isFavourite: favourite, tagOrder: nil)
        scheduleRefresh()
    }

    func setMuted(roomId: String, muted: Bool) async {
        guard let c = client else { return }
        let ns = await c.getNotificationSettings()
        try? await ns.setRoomNotificationMode(roomId: roomId, mode: muted ? .mute : .allMessages)
        scheduleRefresh()
    }

    func updateDisplayName(_ name: String) async {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let c = client else { return }
        if (try? await c.setDisplayName(name: n)) != nil { displayName = n }
    }

    func uploadAvatar(_ data: Data) async -> Bool {
        guard let c = client else { return false }
        do {
            try await c.uploadAvatar(mimeType: "image/jpeg", data: data)
            avatarUrl = (try? await c.avatarUrl()) ?? nil
            return true
        } catch { return false }
    }

    func acceptInvite(roomId: String) async {
        guard let r = room(id: roomId) else { return }
        try? await r.join()
    }

    func declineInvite(roomId: String) async {
        guard let r = room(id: roomId) else { return }
        try? await r.leave()
    }

    // MARK: - Safety: block / delete account

    func loadIgnored() async {
        ignored = ((try? await client?.ignoredUsers()) ?? []).sorted()
    }

    func blockUser(_ id: String) async -> Bool {
        guard let c = client, id != userId else { return false }
        do { try await c.ignoreUser(userId: id) } catch { return false }
        await loadIgnored()
        return true
    }

    func unblockUser(_ id: String) async {
        try? await client?.unignoreUser(userId: id)
        await loadIgnored()
    }

    /// Permanently deactivate the account on the server (password re-check via the Matrix
    /// user-interactive auth flow), then wipe the local session. Returns an error message or nil.
    func deleteAccount(password: String) async -> String? {
        guard let c = client, let session = try? c.session() else { return "尚未登录" }
        let url = URL(string: Config.homeserver + "/_matrix/client/v3/account/deactivate")!
        func post(_ body: [String: Any]) async throws -> (Int, [String: Any]) {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 30
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer " + session.accessToken, forHTTPHeaderField: "Authorization")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, json)
        }
        do {
            var (status, json) = try await post(["erase": true])
            if status == 401, let sid = json["session"] as? String {
                let auth: [String: Any] = [
                    "type": "m.login.password",
                    "identifier": ["type": "m.id.user", "user": Config.shortName(userId)],
                    "password": password,
                    "session": sid,
                ]
                (status, json) = try await post(["erase": true, "auth": auth])
            }
            if status == 200 {
                await logout()
                return nil
            }
            if status == 401 || status == 403 { return "密码不正确" }
            return "删除失败（\(status)），请稍后再试或联系 cert@hkkaifu.com"
        } catch {
            return "网络错误：\(error.localizedDescription)"
        }
    }

    func leaveRoom(roomId: String) async {
        guard let r = room(id: roomId) else { return }
        try? await r.leave()
        AppSettings.shared.forgetRoom(roomId)
    }

    /// Look a person up by plain user name ("alice"); the server suffix is added for them.
    /// People you already have a one-to-one chat with.
    var friends: [Person] {
        var seen = Set<String>()
        var out: [Person] = []
        for r in rooms where r.isDirect && !r.isInvite {
            guard let pid = r.heroIds.first(where: { $0 != userId }), seen.insert(pid).inserted else { continue }
            out.append(Person(userId: pid, displayName: r.name, avatarUrl: r.avatarUrl))
        }
        return out.sorted { ($0.displayName ?? $0.userId).localizedCompare($1.displayName ?? $1.userId) == .orderedAscending }
    }

    func invite(userId uid: String, to room: Room) async throws {
        try await room.inviteUserById(userId: uid)
    }

    func lookupUser(_ input: String) async -> UserProfile? {
        guard let c = client else { return nil }
        let id = Config.fullUserId(input)
        guard id != userId else { return nil }
        return try? await c.getProfile(userId: id)
    }

    func searchUsers(_ term: String) async -> [UserProfile] {
        guard let c = client, term.count >= 1 else { return [] }
        let res = try? await c.searchUsers(searchTerm: term, limit: 20)
        var out = (res?.results ?? []).filter { $0.userId != userId }
        // A plain user name like "alice" should always find that exact account.
        if let exact = await lookupUser(term), !out.contains(where: { $0.userId == exact.userId }) {
            out.insert(exact, at: 0)
        }
        return out
    }

    // MARK: - Push

    func setPushToken(_ hex: String) {
        pendingPushToken = hex
        pushToken = hex
        apnsError = ""
        Task { await registerPushIfPossible() }
    }

    func setApnsError(_ message: String) {
        apnsError = message
    }

    /// Ask for permission (if needed) and make sure iOS hands us an APNs token.
    func refreshPushRegistration(requestIfNeeded: Bool) async {
        let center = UNUserNotificationCenter.current()
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined && requestIfNeeded {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            settings = await center.notificationSettings()
        }
        switch settings.authorizationStatus {
        case .authorized: notificationAuth = "已允许"
        case .denied: notificationAuth = "已拒绝（请到 设置 → 通知 → Parley 打开）"
        case .provisional: notificationAuth = "静默"
        case .ephemeral: notificationAuth = "临时"
        case .notDetermined: notificationAuth = "未询问"
        @unknown default: notificationAuth = "未知"
        }
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            UIApplication.shared.registerForRemoteNotifications()
        }
        await registerPushIfPossible()
    }

    /// Ask our gateway to push to this very device, to check the whole chain APNs -> phone.
    func sendTestPush() async -> String {
        guard let token = pendingPushToken else { return "还没有拿到推送令牌" }
        var r = URLRequest(url: URL(string: Config.pushGatewayURL)!)
        r.httpMethod = "POST"
        r.timeoutInterval = 20
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["notification": [
            "event_id": "$test", "room_id": "!test:parley", "prio": "high",
            "devices": [["app_id": Config.pushAppID, "pushkey": token]]]]
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            if code == 200 && text.contains("\"rejected\":[]") { return "已发出，几秒内应收到通知" }
            if code == 200 { return "苹果拒绝了这个令牌（可能是签名环境不匹配）" }
            return "网关返回 \(code)"
        } catch {
            return "请求失败：\(error.localizedDescription)"
        }
    }

    func registerPushIfPossible() async {
        guard let c = client, let token = pendingPushToken else { return }
        let payload = #"{"aps":{"mutable-content":1,"alert":{"title":"Parley","body":"New message"},"sound":"default"}}"#
        do {
            try await c.setPusher(
                identifiers: PusherIdentifiers(pushkey: token, appId: Config.pushAppID),
                kind: .http(data: HttpPusherData(url: Config.pushGatewayURL,
                                                 format: .eventIdOnly,
                                                 defaultPayload: payload)),
                appDisplayName: Config.appName,
                deviceDisplayName: UIDevice.current.name,
                profileTag: nil,
                lang: "zh",
                append: false)
            pushStatus = "推送已注册"
        } catch {
            pushStatus = "推送注册失败：\(error.localizedDescription)"
        }
    }
}

enum AppError: LocalizedError {
    case notLoggedIn
    var errorDescription: String? { "尚未登录" }
}

/// Short human-readable description of a timeline content (used for list previews and notifications).
func describe(content: TimelineItemContent) -> String {
    switch content {
    case .msgLike(let c):
        switch c.kind {
        case .message(let m):
            switch m.msgType {
            case .image: return "[图片]"
            case .file(let f): return "[文件] \(f.filename)"
            case .video: return "[视频]"
            case .audio: return "[语音]"
            case .location: return "[位置]"
            default: return m.body
            }
        case .sticker: return "[贴纸]"
        case .poll: return "[投票]"
        case .redacted: return "消息已撤回"
        case .unableToDecrypt: return "🔒 加密消息"
        default: return ""
        }
    case .roomMembership: return "成员变动"
    case .rtcNotification: return "[通话]"
    case .callInvite: return "[通话]"
    default: return ""
    }
}
