import SwiftUI
import AVFoundation
import AudioToolbox

enum RingtoneChoice: String, CaseIterable, Identifiable {
    case lounge, alarm, bell, siren, impact, classic, soft, digital, silent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .lounge: return "聊天室铃声（推荐）"
        case .alarm: return "闹钟"
        case .bell: return "清脆铃声"
        case .siren: return "警报"
        case .impact: return "重击"
        case .classic: return "经典电话"
        case .soft: return "轻柔琶音"
        case .digital: return "电子滴滴"
        case .silent: return "静音（仅震动）"
        }
    }
    var fileName: String { "ring_\(rawValue).wav" }
}

enum VibrationMode: String, CaseIterable, Identifiable {
    case system, continuous, strong, heartbeat, off
    var id: String { rawValue }
    /// Gaps (seconds) between vibration pulses; the pattern repeats until the call is answered.
    var pattern: [Double] {
        switch self {
        case .continuous: return [1.2]
        case .strong: return [0.45, 0.45, 1.3]       // three hard pulses, short pause
        case .heartbeat: return [0.3, 1.1]           // thump-thump ... thump-thump
        default: return []
        }
    }
    var title: String {
        switch self {
        case .system: return "系统默认"
        case .continuous: return "持续震动"
        case .strong: return "强力连震"
        case .heartbeat: return "心跳"
        case .off: return "不额外震动"
        }
    }
}

enum MsgAlert: String, CaseIterable, Identifiable {
    case sound, vibrate, off
    var id: String { rawValue }
    var title: String {
        switch self { case .sound: return "提示音"; case .vibrate: return "震动"; case .off: return "静音" }
    }
    var icon: String {
        switch self { case .sound: return "bell.fill"; case .vibrate: return "iphone.radiowaves.left.and.right"; case .off: return "bell.slash.fill" }
    }
}

enum ThemeChoice: String, CaseIterable, Identifiable {
    case auto, system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "夜间自动（19:00–07:00 深色）"
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    func scheme(night: Bool) -> ColorScheme? {
        switch self {
        case .auto: return night ? .dark : .light
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// User preferences. Everything the notification extension needs lives in the shared App Group.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard
    private let g = Config.sharedDefaults

    @Published var ringtone: RingtoneChoice { didSet { d.set(ringtone.rawValue, forKey: "ringtone.v2") } }
    @Published var vibration: VibrationMode { didSet { d.set(vibration.rawValue, forKey: "vibration") } }
    @Published var lowDataCalls: Bool { didSet { d.set(lowDataCalls, forKey: "lowDataCalls") } }
    @Published var theme: ThemeChoice { didSet { d.set(theme.rawValue, forKey: "theme"); refreshNight() } }
    @Published private(set) var isNight = AppSettings.computeNight()
    var scheme: ColorScheme? { theme.scheme(night: isNight) }

    nonisolated static func computeNight(_ date: Date = Date()) -> Bool {
        let h = Calendar.current.component(.hour, from: date)
        return h >= 19 || h < 7
    }
    func refreshNight() { let n = Self.computeNight(); if n != isNight { isNight = n } }
    private var nightTimer: Timer?
    @Published var msgAlert: MsgAlert { didSet { d.set(msgAlert.rawValue, forKey: "msgAlert") } }
    @Published var chatFontSize: Double { didSet { d.set(chatFontSize, forKey: "chatFontSize") } }
    @Published var showPreview: Bool { didSet { g.set(showPreview, forKey: "showPreview") } }
    @Published var notifySound: Bool { didSet { g.set(notifySound, forKey: "notifySound") } }
    @Published var enterToSend: Bool { didSet { d.set(enterToSend, forKey: "enterToSend") } }
    /// Tell the other side that we are typing / that we have read their messages.
    @Published var sendTyping: Bool { didSet { d.set(sendTyping, forKey: "sendTyping") } }
    @Published var sendReceipts: Bool { didSet { d.set(sendReceipts, forKey: "sendReceipts") } }

    private init() {
        let d = UserDefaults.standard
        let g = Config.sharedDefaults
        ringtone = RingtoneChoice(rawValue: d.string(forKey: "ringtone.v2") ?? "") ?? .lounge
        vibration = VibrationMode(rawValue: d.string(forKey: "vibration") ?? "") ?? .continuous
        lowDataCalls = d.bool(forKey: "lowDataCalls")
        theme = ThemeChoice(rawValue: d.string(forKey: "theme") ?? "") ?? .auto
        msgAlert = MsgAlert(rawValue: d.string(forKey: "msgAlert") ?? "") ?? .sound
        let fs = d.double(forKey: "chatFontSize")
        chatFontSize = fs == 0 ? 16 : fs
        showPreview = g.object(forKey: "showPreview") as? Bool ?? true
        notifySound = g.object(forKey: "notifySound") as? Bool ?? true
        enterToSend = d.bool(forKey: "enterToSend")
        sendTyping = d.object(forKey: "sendTyping") as? Bool ?? true
        sendReceipts = d.object(forKey: "sendReceipts") as? Bool ?? true
        nightTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshNight() }
        }
    }

    // MARK: local chat state (drafts, messages hidden on this device only, recent emoji)
    func draft(for roomId: String) -> String { d.string(forKey: "draft." + roomId) ?? "" }
    func setDraft(_ t: String, for roomId: String) {
        if t.isEmpty { d.removeObject(forKey: "draft." + roomId) } else { d.set(t, forKey: "draft." + roomId) }
    }
    func hiddenIds(for roomId: String) -> Set<String> { Set(d.stringArray(forKey: "hidden." + roomId) ?? []) }
    func hide(_ ids: [String], in roomId: String) {
        guard !ids.isEmpty else { return }
        var all = d.stringArray(forKey: "hidden." + roomId) ?? []
        all.append(contentsOf: ids)
        d.set(Array(all.suffix(5000)), forKey: "hidden." + roomId)
    }
    /// Messages up to this server timestamp are hidden ("clear chat for me").
    func clearedAt(for roomId: String) -> Date {
        Date(timeIntervalSince1970: d.double(forKey: "clearedAt." + roomId))
    }
    func setClearedAt(_ date: Date?, for roomId: String) {
        if let date { d.set(date.timeIntervalSince1970, forKey: "clearedAt." + roomId) }
        else { d.removeObject(forKey: "clearedAt." + roomId) }
    }
    /// Forget everything kept locally for a chat we left.
    func forgetRoom(_ roomId: String) {
        for k in ["draft.", "hidden.", "clearedAt.", "msgAlert."] { d.removeObject(forKey: k + roomId) }
    }
    @Published var recentEmoji: [String] = UserDefaults.standard.stringArray(forKey: "recentEmoji") ?? []
    func addRecentEmoji(_ e: String) {
        var r = recentEmoji.filter { $0 != e }
        r.insert(e, at: 0)
        recentEmoji = Array(r.prefix(24))
        d.set(recentEmoji, forKey: "recentEmoji")
    }

    // MARK: ringtone preview
    // MARK: per-contact personalisation (kept on this device)
    @Published private(set) var contactRev = 0
    func nickname(for userId: String) -> String? {
        let n = d.string(forKey: "contact.nick." + userId)?.trimmingCharacters(in: .whitespaces)
        return (n?.isEmpty ?? true) ? nil : n
    }
    func setNickname(_ n: String, for userId: String) {
        d.set(n.trimmingCharacters(in: .whitespaces), forKey: "contact.nick." + userId); contactRev += 1
    }
    /// nil = follow the global ringtone
    func contactRingtone(for userId: String) -> RingtoneChoice? {
        d.string(forKey: "contact.ring." + userId).flatMap(RingtoneChoice.init(rawValue:))
    }
    func setContactRingtone(_ r: RingtoneChoice?, for userId: String) {
        if let r { d.set(r.rawValue, forKey: "contact.ring." + userId) } else { d.removeObject(forKey: "contact.ring." + userId) }
        contactRev += 1
    }
    func callRingtone(for userId: String) -> RingtoneChoice { contactRingtone(for: userId) ?? ringtone }
    func hasChatAlert(for roomId: String) -> Bool { d.string(forKey: "msgAlert." + roomId) != nil }
    func clearAlert(for roomId: String) { d.removeObject(forKey: "msgAlert." + roomId); contactRev += 1 }

    /// How messages arriving in an open chat are announced; each chat remembers its own choice.
    func alert(for roomId: String) -> MsgAlert {
        MsgAlert(rawValue: d.string(forKey: "msgAlert." + roomId) ?? "") ?? msgAlert
    }
    func setAlert(_ a: MsgAlert, for roomId: String) { d.set(a.rawValue, forKey: "msgAlert." + roomId) }

    func playIncoming(roomId: String) {
        switch alert(for: roomId) {
        case .sound: playChime()
        case .vibrate: AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        case .off: break
        }
    }

    private var chimePlayer: AVAudioPlayer?
    /// The short new-message sound from the web chat room.
    func playChime() {
        guard notifySound, let url = Bundle.main.url(forResource: "chime", withExtension: "wav") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        chimePlayer = try? AVAudioPlayer(contentsOf: url)
        chimePlayer?.volume = 0.8
        chimePlayer?.play()
    }

    private var player: AVAudioPlayer?
    private var previewStop: DispatchWorkItem?
    func preview(_ r: RingtoneChoice) {
        player?.stop()
        guard r != .silent, let url = Bundle.main.url(forResource: "ring_\(r.rawValue)", withExtension: "wav") else {
            if r == .silent { AudioServicesPlaySystemSound(kSystemSoundID_Vibrate) }
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
        previewStop?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.player?.stop() }
        previewStop = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: w)
    }
}
