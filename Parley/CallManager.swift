import Foundation
import AVFoundation
import AudioToolbox
import CallKit
import PushKit
import Network
import UIKit
import LiveKit

enum CallPhase: Equatable { case idle, outgoing, incoming, active, ended }

/// Receives LiveKit callbacks (on arbitrary threads) and forwards them as plain closures.
private final class RoomObserver: RoomDelegate, @unchecked Sendable {
    var onReconnecting: (() -> Void)?
    var onReconnected: (() -> Void)?
    var onDisconnect: ((Room) -> Void)?
    var onQuality: ((Bool) -> Void)?
    var onQualityLevel: ((ConnectionQuality) -> Void)?

    func roomIsReconnecting(_ room: Room) { onReconnecting?() }
    func roomDidReconnect(_ room: Room) { onReconnected?() }
    func room(_ room: Room, didDisconnectWithError error: LiveKitError?) { onDisconnect?(room) }
    func room(_ room: Room, participant: Participant, didUpdateConnectionQuality quality: ConnectionQuality) {
        guard participant is LocalParticipant else { return }
        onQuality?(quality == .poor || quality == .lost)
        onQualityLevel?(quality)
    }
}

/// CallKit + PushKit callbacks. Everything is delivered on the main queue.
final class CallKitDelegate: NSObject, CXProviderDelegate, PKPushRegistryDelegate {
    // MARK: PushKit
    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        let hex = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        MainActor.assumeIsolated { CallManager.shared.setVoipToken(hex) }
    }

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                      for type: PKPushType, completion: @escaping () -> Void) {
        let dict = payload.dictionaryPayload
        MainActor.assumeIsolated { CallManager.shared.handleVoIP(payload: dict, completion: completion) }
    }

    // MARK: CallKit
    func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated { CallManager.shared.providerReset() }
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated { CallManager.shared.performStart(action) }
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated { CallManager.shared.performAnswer(action) }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated { CallManager.shared.performEnd(action) }
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated { CallManager.shared.performMute(action) }
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { CallManager.shared.audioDidActivate() }
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { CallManager.shared.audioDidDeactivate() }
    }
}

@MainActor
final class CallManager: ObservableObject {
    static let shared = CallManager()

    // UI state
    @Published var phase: CallPhase = .idle
    @Published var peerName = ""
    @Published var peerStatus = "online"      // online | away | weak | gone
    @Published var mediaConnected = false
    @Published var reconnecting = false
    @Published var localPoor = false
    @Published var muted = false
    @Published var speaker = false
    @Published var duration = 0
    @Published var endMessage: String?
    @Published var alertMessage: String?

    private let kit = CallKitDelegate()
    private var provider: CXProvider?
    private let controller = CXCallController()
    private var registry: PKPushRegistry?
    private var voipToken: String?
    private var started = false

    private var callId = ""
    private var callUUID = UUID()
    private var peerId = ""
    private var isOutgoing = false
    private var endAsDecline = false
    @Published var answering = false
    private var join: (url: String, token: String)?
    private var room: Room?
    private var joining = false
    // Adaptive audio compression (used when both ends run Parley).
    enum AudioProfile: Int { case normal = 0, low, minimal }
    private var peerIsParley = true
    private var qualityLevel: ConnectionQuality = .good
    @Published private(set) var profile: AudioProfile = .normal
    private var betterSince: Date?
    private var lastSwitch = Date.distantPast
    private var adaptTask: Task<Void, Never>?
    private let observer = RoomObserver()
    private var audioActive = false
    private var activeSince: Date?
    private var lastPingOK = Date()
    private var networkOK = true
    private var pingTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var ringback: AVAudioPlayer?
    private var vibrateTask: Task<Void, Never>?
    private var inAppRing: AVAudioPlayer?
    private var ringWatch: Task<Void, Never>?
    private let monitor = NWPathMonitor()

    private var answeredLocked = false
    private var rejoins = 0
    private var watchTask: Task<Void, Never>?

    /// Small on-device call journal (Settings > 高级诊断) so a bad call can be explained afterwards.
    nonisolated static func log(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        var a = UserDefaults.standard.stringArray(forKey: "callLog") ?? []
        a.append("\(f.string(from: Date())) \(s)")
        UserDefaults.standard.set(Array(a.suffix(60)), forKey: "callLog")
    }

    private init() {}

    // MARK: - Lifecycle

    /// Call once at launch (PushKit must be registered early so a VoIP push can wake us).
    func start() {
        guard !started else { return }
        started = true
        let p = CXProvider(configuration: makeConfig())
        p.setDelegate(kit, queue: .main)
        provider = p
        let reg = PKPushRegistry(queue: .main)
        reg.delegate = kit
        reg.desiredPushTypes = [.voIP]
        registry = reg

        observer.onReconnecting = { [weak self] in Task { @MainActor in self?.reconnecting = true } }
        observer.onReconnected = { [weak self] in Task { @MainActor in self?.reconnecting = false } }
        observer.onDisconnect = { [weak self] old in Task { @MainActor in
            guard let self, old === self.room else { return }      // ignore rooms we replaced on purpose
            Self.log("房间断开，重新加入"); self.roomDropped()
        } }
        observer.onQuality = { [weak self] poor in Task { @MainActor in self?.localPoor = poor } }
        observer.onQualityLevel = { [weak self] q in Task { @MainActor in self?.qualityLevel = q } }

        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.networkOK = path.status == .satisfied }
        }
        monitor.start(queue: DispatchQueue(label: "parley.net"))
    }

    func onLogin() {
        start()
        if AVAudioApplication.shared.recordPermission == .undetermined {
            AVAudioApplication.requestRecordPermission { _ in }
        }
        registerVoip()
        Task { await checkPending() }
    }

    func onLogout() {
        if phase != .idle { hangUp() }
        Task { _ = try? await CallAPI.send("/device", method: "DELETE", timeout: 5) }
    }

    func appBecameActive() {
        maybeRejoinAfterUnlock()
        registerVoip()
        Task { await checkPending() }
    }

    func setVoipToken(_ hex: String) {
        voipToken = hex
        registerVoip()
    }

    private func registerVoip() {
        guard let t = voipToken, SessionStore.load() != nil else { return }
        Task { _ = try? await CallAPI.send("/device", body: ["voip_token": t], timeout: 10) }
    }

    /// Fallback if the VoIP push was late or lost: ring for a call that is still waiting for us.
    private func checkPending() async {
        guard phase == .idle, SessionStore.load() != nil,
              let r = try? await CallAPI.send("/pending", method: "GET", timeout: 6), r.status == 200,
              let calls = r.json["calls"] as? [[String: Any]],
              let c = calls.first, let id = c["call_id"] as? String, phase == .idle else { return }
        handleVoIP(payload: ["type": "incoming", "call_id": id,
                             "caller_id": c["caller_id"] as? String ?? "",
                             "caller_name": c["caller_name"] as? String ?? ""],
                   completion: {})
    }

    private func makeConfig(silent: Bool = false, caller: String = "") -> CXProviderConfiguration {
        let c = CXProviderConfiguration()
        c.supportsVideo = false
        c.maximumCallGroups = 1
        c.maximumCallsPerCallGroup = 1
        c.supportedHandleTypes = [.generic]
        c.includesCallsInRecents = false   // cancel/busy pushes show a throw-away call; keep Recents clean
        c.ringtoneSound = silent ? RingtoneChoice.silent.fileName : AppSettings.shared.callRingtone(for: caller).fileName
        return c
    }

    // MARK: - Starting / answering / ending (UI entry points)

    func startCall(to userId: String, name: String, roomId: String? = nil) async {
        start()
        guard phase == .idle else { return }
        guard await requestMic() else {
            alertMessage = "需要麦克风权限才能通话。请到 设置 → Parley → 麦克风 中允许。"
            return
        }
        do {
            let r = try await CallAPI.send("/invite", body: ["callee": userId, "room_id": roomId ?? ""], timeout: 12)
            if r.status == 409 {
                alertMessage = "对方正在通话中，请稍后再拨"
                return
            }
            if r.status == 422 {
                alertMessage = (r.json["error"] as? String) == "encrypted"
                    ? "这个会话开启了端到端加密，无法与对方的 Element 通话。请新建一个会话再试。"
                    : "找不到与对方的单聊会话，请先发一条消息再拨打。"
                return
            }
            guard r.status == 200, let id = r.json["call_id"] as? String,
                  let url = r.json["livekit_url"] as? String, let token = r.json["token"] as? String else {
                alertMessage = "呼叫失败，请检查网络后重试"
                return
            }
            begin(id: id, outgoing: true, peerId: userId, name: name)
            peerIsParley = (r.json["push"] as? String) != "element"
            join = (url, token)
            let action = CXStartCallAction(call: callUUID, handle: CXHandle(type: .generic, value: userId))
            action.isVideo = false
            action.contactIdentifier = name
            try await controller.request(CXTransaction(action: action))
        } catch {
            if phase == .idle { alertMessage = "呼叫失败，网络不通或服务器无响应" }
            else { localEnd(message: "呼叫失败") }
        }
    }

    func answer() {
        guard phase == .incoming else { return }
        controller.request(CXTransaction(action: CXAnswerCallAction(call: callUUID))) { [weak self] err in
            if err != nil { Task { @MainActor in self?.performAnswerDirect() } }
        }
    }

    func hangUp() {
        guard phase != .idle, phase != .ended else { return }
        endAsDecline = (phase == .incoming)
        controller.request(CXTransaction(action: CXEndCallAction(call: callUUID))) { [weak self] err in
            // CallKit does not know the call (e.g. never reported): just tear down ourselves.
            if err != nil { Task { @MainActor in self?.localEnd(message: nil) } }
        }
        // Hanging up must feel instant even with a bad network.
        phase = .ended
        endMessage = "通话已结束"
    }

    func toggleMute() {
        setMuted(!muted)
        controller.request(CXTransaction(action: CXSetMutedCallAction(call: callUUID, muted: muted))) { _ in }
    }

    func toggleSpeaker() {
        speaker.toggle()
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(speaker ? .speaker : .none)
    }

    // MARK: - VoIP push

    func handleVoIP(payload: [AnyHashable: Any], completion: @escaping () -> Void) {
        start()
        let type = payload["type"] as? String ?? "incoming"
        let id = payload["call_id"] as? String ?? ""
        let uuid = Self.uuid(from: id) ?? UUID()
        let callerId = payload["caller_id"] as? String ?? ""
        let name = AppSettings.shared.nickname(for: callerId)
            ?? (payload["caller_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Config.shortName(callerId)

        // iOS requires EVERY VoIP push to be answered with a reported incoming call; skipping one
        // (even a cancel) gets the app throttled and later calls stop ringing. So cancel / busy /
        // duplicate pushes all report a throw-away call that is ended at once.
        if type == "cancel" {
            if callId == id, phase != .idle {
                provider?.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
                teardown(message: "对方已取消")
            }
            flashCall(uuid: UUID(), name: name, completion: completion)
            return
        }
        if phase != .idle {
            if callId != id {
                // Already talking to someone else: tell the server we are busy.
                Task { _ = try? await CallAPI.send("/\(id)/decline", timeout: 5) }
            }
            flashCall(uuid: UUID(), name: name, completion: completion)
            return
        }
        // App on screen: ring ourselves (loud, ignores the silent switch) and keep CallKit quiet.
        let foreground = UIApplication.shared.applicationState == .active
        provider?.configuration = makeConfig(silent: foreground, caller: callerId)
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: callerId.isEmpty ? name : callerId)
        update.localizedCallerName = name
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        provider?.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            Task { @MainActor in
                guard let self else { completion(); return }
                if error == nil {
                    self.begin(id: id, outgoing: false, peerId: callerId, name: name)
                    self.startVibration()
                    if foreground { self.startInAppRing() }
                } else {
                    // Do-not-disturb etc: tell the caller we are not taking it.
                    _ = try? await CallAPI.send("/\(id)/decline", timeout: 5)
                }
                completion()
            }
        }
    }

    private func flashCall(uuid: UUID, name: String, completion: @escaping () -> Void) {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: name)
        update.localizedCallerName = name
        if phase == .idle { provider?.configuration = makeConfig(silent: true) }  // never retune a ringing call
        provider?.reportNewIncomingCall(with: uuid, update: update) { [weak self] _ in
            Task { @MainActor in
                self?.provider?.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
                completion()
            }
        }
    }

    // MARK: - CallKit actions

    func performStart(_ action: CXStartCallAction) {
        let update = CXCallUpdate()
        update.remoteHandle = action.handle
        update.localizedCallerName = peerName
        update.hasVideo = false
        provider?.reportCall(with: action.callUUID, updated: update)
        provider?.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
        action.fulfill()
    }

    func performAnswer(_ action: CXAnswerCallAction) {
        guard action.callUUID == callUUID, phase == .incoming else { action.fail(); return }
        action.fulfill()
        performAnswerDirect()
    }

    private func performAnswerDirect() {
        guard phase == .incoming else { return }
        stopVibration()
        stopInAppRing()
        isOutgoing = false
        answering = true
        answeredLocked = UIApplication.shared.applicationState != .active
        Self.log("接听（\(answeredLocked ? "锁屏/后台" : "前台")）")
        Task { await accept() }
    }

    func performEnd(_ action: CXEndCallAction) {
        action.fulfill()
        guard phase != .idle else { return }
        if phase == .incoming { endAsDecline = true }
        localEnd(message: nil)
    }

    func performMute(_ action: CXSetMutedCallAction) {
        action.fulfill()
        setMuted(action.isMuted)
    }

    func providerReset() {
        teardown(message: nil)
    }

    func audioDidActivate() {
        audioActive = true
        Self.log("系统音频会话已激活")
        stopInAppRing()
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
        try? s.overrideOutputAudioPort(speaker ? .speaker : .none)
        if phase == .outgoing { startRingback() }
        tryJoin()
    }

    func audioDidDeactivate() {
        audioActive = false
        stopRingback()
    }

    // MARK: - Call flow

    private func begin(id: String, outgoing: Bool, peerId: String, name: String) {
        callId = id
        callUUID = Self.uuid(from: id) ?? UUID()
        isOutgoing = outgoing
        endAsDecline = false
        answering = false
        answeredLocked = false
        rejoins = 0
        Self.log(outgoing ? "发起通话" : "收到来电")
        self.peerId = peerId
        peerName = name
        phase = outgoing ? .outgoing : .incoming
        peerStatus = "online"
        mediaConnected = false
        reconnecting = false
        localPoor = false
        peerIsParley = true
        qualityLevel = .good
        profile = AppSettings.shared.lowDataCalls ? .low : .normal
        betterSince = nil
        muted = false
        speaker = false
        duration = 0
        endMessage = nil
        activeSince = nil
        join = nil
        lastPingOK = Date()
        startPing()
        startTick()
    }

    private func accept() async {
        let id = callId
        for _ in 0..<5 {
            guard id == callId, phase == .incoming else { return }
            if let r = try? await CallAPI.send("/\(id)/accept", timeout: 6) {
                if r.status == 200, let url = r.json["livekit_url"] as? String, let token = r.json["token"] as? String {
                    join = (url, token)
                    phase = .active
                    activeSince = Date()
                    Self.log("已向服务器确认接听（音频会话\(audioActive ? "已" : "未")激活）")
                    tryJoin()
                    armJoinFallback()
                    return
                }
                if r.status == 409 || r.status == 404 {
                    let reason = r.json["reason"] as? String ?? "cancelled"
                    remoteEnded(reason: reason)
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        provider?.reportCall(with: callUUID, endedAt: Date(), reason: .failed)
        teardown(message: "网络太差，无法接通")
    }

    /// Answered from the lock screen the system sometimes never hands us the call audio session
    /// (the server then sees the callee accept but never join). Do not wait for it forever: take the
    /// audio session ourselves and join the voice channel anyway.
    private func armJoinFallback() {
        let id = callId
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, id == self.callId, self.phase == .active, self.room == nil, !self.joining,
                  self.join != nil, !self.audioActive else { return }
            Self.log("2.5 秒内未收到系统音频会话，自行激活并加入")
            let s = AVAudioSession.sharedInstance()
            do {
                try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
                try s.setActive(true)
            } catch {
                Self.log("自行激活音频会话失败：\(error.localizedDescription)")
            }
            self.audioActive = true
            self.tryJoin()
        }
    }

    private func tryJoin() {
        guard audioActive, let j = join, room == nil, !joining, phase == .active || phase == .outgoing else { return }
        joining = true
        Self.log("开始加入语音通道")
        Task { await connect(url: j.url, token: j.token, attempt: 0) }
    }

    private func connect(url: String, token: String, attempt: Int) async {
        AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false
        let options = RoomOptions(
            defaultAudioPublishOptions: publishOptions(for: profile),
            singlePeerConnection: false)
        let r = Room(delegate: observer, roomOptions: options)
        room = r
        do {
            try await r.connect(url: url, token: token,
                                connectOptions: ConnectOptions(autoSubscribe: true, reconnectAttempts: 30,
                                                               reconnectAttemptDelay: 0.3, reconnectMaxDelay: 3))
            _ = try await r.localParticipant.setMicrophone(enabled: !muted)
            joining = false
            mediaConnected = true
            reconnecting = false
            if activeSince == nil { activeSince = Date() }
            Self.log("语音通道已连接")
            startAdapt()
            startWatch()
            maybeRejoinAfterUnlock()
        } catch {
            Self.log("语音通道连接失败(第\(attempt + 1)次)：\(error.localizedDescription)")
            room = nil
            joining = false
            guard callId != "", phase == .active || phase == .outgoing else { return }
            if attempt < 3 {
                reconnecting = true
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard callId != "", phase == .active || phase == .outgoing else { return }
                joining = true
                await connect(url: url, token: token, attempt: attempt + 1)
            } else {
                alertMessage = "语音通道连接失败，请检查网络"
                hangUp()
            }
        }
    }

    // MARK: - Adaptive audio compression

    /// Opus bitrate per profile. Parley <-> Parley can safely go much lower: Opus stays intelligible
    /// at 10 kbps and RED + DTX hide loss and save bandwidth. Calls with Element keep conservative rates.
    private func bitrate(for p: AudioProfile) -> Int {
        if peerIsParley {
            switch p { case .normal: return 20_000; case .low: return 10_000; case .minimal: return 6_000 }
        }
        switch p { case .normal: return 24_000; case .low: return 12_000; case .minimal: return 8_000 }
    }

    private func publishOptions(for p: AudioProfile) -> AudioPublishOptions {
        AudioPublishOptions(encoding: AudioEncoding(maxBitrate: bitrate(for: p)), dtx: true, red: true)
    }

    private func startAdapt() {
        adaptTask?.cancel()
        adaptTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await self?.adaptTick()
            }
        }
    }

    private func adaptTick() async {
        guard room != nil, mediaConnected, !muted else { return }
        let best: AudioProfile = AppSettings.shared.lowDataCalls ? .low : .normal
        var desired: AudioProfile = best
        if reconnecting || qualityLevel == .lost { desired = .minimal }
        else if qualityLevel == .poor || !networkOK { desired = AudioProfile(rawValue: max(best.rawValue, AudioProfile.low.rawValue)) ?? .low }
        let now = Date()
        if desired.rawValue > profile.rawValue {                 // worse: react quickly
            betterSince = nil
            if now.timeIntervalSince(lastSwitch) > 3 { await switchProfile(desired) }
        } else if desired.rawValue < profile.rawValue {          // better: be patient, one step at a time
            if betterSince == nil { betterSince = now }
            if let b = betterSince, now.timeIntervalSince(b) > 12 {
                betterSince = nil
                await switchProfile(AudioProfile(rawValue: profile.rawValue - 1) ?? .normal)
            }
        } else {
            betterSince = nil
        }
    }

    private func switchProfile(_ p: AudioProfile) async {
        guard let r = room, !muted else { return }
        profile = p
        lastSwitch = Date()
        do {
            if let pub = r.localParticipant.localAudioTracks.first(where: { $0.source == .microphone }) {
                try await r.localParticipant.unpublish(publication: pub)
            }
            _ = try await r.localParticipant.setMicrophone(enabled: true, publishOptions: publishOptions(for: p))
        } catch {
            // keep going with whatever is published; the next tick will retry
        }
    }

    // MARK: - Audio self-healing

    /// Answered from the lock screen: the audio engine was started while the app was still in the
    /// background. Once the user unlocks, rebuild the voice connection so playback/capture start fresh.
    private func maybeRejoinAfterUnlock() {
        guard answeredLocked, phase == .active, mediaConnected,
              UIApplication.shared.applicationState == .active else { return }
        answeredLocked = false
        rejoin(reason: "解锁后重建音频")
    }

    /// After connecting: if the peer is in the room but none of their audio is arriving, join again (max 2x).
    private func startWatch() {
        watchTask?.cancel()
        let id = callId
        watchTask = Task { @MainActor [weak self] in
            for _ in 0..<3 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, !Task.isCancelled, id == self.callId, self.phase == .active,
                      self.mediaConnected, let r = self.room else { return }
                let peers = Array(r.remoteParticipants.values)
                if peers.isEmpty { continue }
                let hearing = peers.contains { p in p.audioTracks.contains { $0.isSubscribed } }
                if hearing { return }
                if self.rejoins < 2 {
                    self.rejoins += 1
                    self.rejoin(reason: "收不到对方音频")
                    return
                }
            }
        }
    }

    private func rejoin(reason: String) {
        guard phase == .active, let j = join, !joining else { return }
        Self.log("重新加入：\(reason)")
        let old = room
        room = nil
        mediaConnected = false
        reconnecting = true
        joining = true
        let spk = speaker
        Task {
            await old?.disconnect()
            let s = AVAudioSession.sharedInstance()
            try? s.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
            try? s.overrideOutputAudioPort(spk ? .speaker : .none)
            await connect(url: j.url, token: j.token, attempt: 0)
        }
    }

    /// LiveKit gave up reconnecting on its own: join again with the same token.
    private func roomDropped() {
        guard phase == .active || phase == .outgoing, let j = join, !joining else { return }
        room = nil
        mediaConnected = false
        reconnecting = true
        joining = true
        Task { await connect(url: j.url, token: j.token, attempt: 0) }
    }

    private func setMuted(_ m: Bool) {
        muted = m
        if let r = room { Task { _ = try? await r.localParticipant.setMicrophone(enabled: !m) } }
    }

    // MARK: - Heartbeat

    private func startPing() {
        pingTask?.cancel()
        let id = callId
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pingOnce(id)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func pingOnce(_ id: String) async {
        guard id == callId, phase == .outgoing || phase == .incoming || phase == .active else { return }
        let poor = localPoor || !networkOK || reconnecting
        let app = UIApplication.shared.applicationState == .background ? "background" : "active"
        do {
            let r = try await CallAPI.send("/\(id)/ping", body: ["app_state": app, "net": poor ? "poor" : "good"], timeout: 4)
            guard id == callId else { return }
            if r.status == 404 { remoteEnded(reason: "cancelled"); return }
            guard r.status == 200 else { return }
            lastPingOK = Date()
            apply(r.json)
        } catch {
            guard id == callId else { return }
            // No answer from the server for a long time: the call cannot be saved.
            if Date().timeIntervalSince(lastPingOK) > 40 {
                provider?.reportCall(with: callUUID, endedAt: Date(), reason: .failed)
                teardown(message: "网络中断，通话已结束")
            }
        }
    }

    private func apply(_ j: [String: Any]) {
        let state = j["state"] as? String ?? ""
        if let p = j["peer"] as? String { peerStatus = p }
        if state == "ended" {
            remoteEnded(reason: j["reason"] as? String ?? "hangup")
            return
        }
        if state == "active" {
            if phase == .outgoing {
                phase = .active
                stopRingback()
                tryJoin()
            }
            if let d = j["duration"] as? Double { activeSince = Date().addingTimeInterval(-d) }
            else if let d = j["duration"] as? Int { activeSince = Date().addingTimeInterval(-Double(d)) }
        }
    }

    private func remoteEnded(reason: String) {
        let text: String
        let cx: CXCallEndedReason
        switch reason {
        case "declined": text = "对方已拒绝"; cx = .remoteEnded
        case "missed": text = isOutgoing ? "对方无人接听" : "未接来电"; cx = .unanswered
        case "cancelled": text = isOutgoing ? "已取消" : "对方已取消"; cx = .remoteEnded
        case "lost": text = "通话因网络中断而结束"; cx = .failed
        case "busy": text = "对方正在通话中"; cx = .remoteEnded
        default: text = "对方已挂断"; cx = .remoteEnded
        }
        if phase != .idle && phase != .ended {
            provider?.reportCall(with: callUUID, endedAt: Date(), reason: cx)
        }
        teardown(message: text)
    }

    /// We ended it: tell the server (with retries, so a flaky network still ends the call for the peer).
    private func localEnd(message: String?) {
        guard !callId.isEmpty else { teardown(message: message); return }
        let path = (endAsDecline || phase == .incoming) ? "/\(callId)/decline" : "/\(callId)/end"
        Task.detached {
            for _ in 0..<5 {
                if let r = try? await CallAPI.send(path, timeout: 5), r.status < 500 { break }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        teardown(message: message ?? "通话已结束")
    }

    private func teardown(message: String?) {
        pingTask?.cancel(); pingTask = nil
        tickTask?.cancel(); tickTask = nil
        adaptTask?.cancel(); adaptTask = nil
        watchTask?.cancel(); watchTask = nil
        stopRingback()
        stopVibration()
        stopInAppRing()
        let r = room
        room = nil
        joining = false
        join = nil
        if let r { Task { await r.disconnect() } }
        callId = ""
        mediaConnected = false
        reconnecting = false
        guard phase != .idle else { return }
        phase = .ended
        endMessage = message ?? endMessage ?? "通话已结束"
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.phase == .ended, self.callId.isEmpty else { return }
            self.phase = .idle
            self.endMessage = nil
        }
    }

    // MARK: - Timer, ringback, vibration

    private func startTick() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                if self.phase == .active, self.mediaConnected, let s = self.activeSince {
                    self.duration = max(0, Int(Date().timeIntervalSince(s)))
                }
            }
        }
    }

    private func startRingback() {
        guard ringback == nil, let url = Bundle.main.url(forResource: "ringback", withExtension: "wav") else { return }
        ringback = try? AVAudioPlayer(contentsOf: url)
        ringback?.numberOfLoops = -1
        ringback?.play()
    }

    private func stopRingback() {
        ringback?.stop()
        ringback = nil
    }

    /// Own vibration pattern for as long as the call rings (CallKit itself vibrates too when the
    /// phone is locked; this covers the on-screen case and the stronger patterns).
    private func startVibration() {
        stopVibration()
        let pat = AppSettings.shared.vibration.pattern
        guard !pat.isEmpty else { return }
        vibrateTask = Task { @MainActor in
            var i = 0
            while !Task.isCancelled {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                try? await Task.sleep(nanoseconds: UInt64(pat[i % pat.count] * 1_000_000_000))
                i += 1
            }
        }
    }

    private func stopVibration() {
        vibrateTask?.cancel()
        vibrateTask = nil
    }

    private func startInAppRing() {
        stopInAppRing()
        let tone = AppSettings.shared.callRingtone(for: peerId)
        guard tone != .silent,
              let url = Bundle.main.url(forResource: "ring_\(tone.rawValue)", withExtension: "wav") else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.duckOthers])
        try? s.setActive(true)
        inAppRing = try? AVAudioPlayer(contentsOf: url)
        inAppRing?.numberOfLoops = -1
        inAppRing?.volume = 1
        inAppRing?.play()
        // CallKit can interrupt our player; keep it going until the call is answered or ends.
        ringWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, let p = self.inAppRing else { return }
                if !p.isPlaying {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    p.play()
                }
            }
        }
    }

    private func stopInAppRing() {
        ringWatch?.cancel()
        ringWatch = nil
        inAppRing?.stop()
        inAppRing = nil
    }

    // MARK: - Helpers

    private func requestMic() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { cont.resume(returning: $0) }
        }
    }

    /// 32 hex characters -> UUID
    static func uuid(from hex: String) -> UUID? {
        let h = hex.replacingOccurrences(of: "-", with: "")
        guard h.count == 32 else { return nil }
        let s = "\(h.prefix(8))-\(h.dropFirst(8).prefix(4))-\(h.dropFirst(12).prefix(4))-\(h.dropFirst(16).prefix(4))-\(h.dropFirst(20))"
        return UUID(uuidString: s)
    }

    var timeString: String {
        String(format: "%02d:%02d", duration / 60, duration % 60)
    }

    var statusText: String {
        switch phase {
        case .idle: return ""
        case .incoming: return answering ? "正在接通…" : "邀请你语音通话"
        case .outgoing:
            return peerStatus == "weak" ? "对方网络不佳，仍在呼叫…" : "正在呼叫…"
        case .active:
            if !mediaConnected { return reconnecting ? "正在重新连接…" : "正在接通…" }
            switch peerStatus {
            case "away": return "\(timeString)\n对方暂时离开了 App，通话仍在继续"
            case "weak": return "\(timeString)\n对方信号不佳，等待恢复…"
            default: return timeString
            }
        case .ended: return endMessage ?? "通话已结束"
        }
    }

    var warning: String? {
        guard phase == .active || phase == .outgoing else { return nil }
        if reconnecting { return "正在重新连接，请稍候…" }
        if localPoor || !networkOK {
            return profile == .normal ? "你的网络不稳定，正在尽力保持通话"
                : "网络较差，已自动压缩音质（\(bitrate(for: profile) / 1000) kbps）以保持通话流畅"
        }
        return nil
    }
}
