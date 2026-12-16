import SwiftUI
import AVFoundation
import AudioToolbox

enum RingtoneChoice: String, CaseIterable, Identifiable {
    case classic, soft, digital, silent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: return "经典电话"
        case .soft: return "轻柔琶音"
        case .digital: return "电子滴滴"
        case .silent: return "静音（仅震动）"
        }
    }
    var fileName: String { "ring_\(rawValue).wav" }
}

enum VibrationMode: String, CaseIterable, Identifiable {
    case system, continuous, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "系统默认"
        case .continuous: return "持续震动"
        case .off: return "不额外震动"
        }
    }
}

enum ThemeChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var scheme: ColorScheme? {
        switch self {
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

    @Published var ringtone: RingtoneChoice { didSet { d.set(ringtone.rawValue, forKey: "ringtone") } }
    @Published var vibration: VibrationMode { didSet { d.set(vibration.rawValue, forKey: "vibration") } }
    @Published var lowDataCalls: Bool { didSet { d.set(lowDataCalls, forKey: "lowDataCalls") } }
    @Published var theme: ThemeChoice { didSet { d.set(theme.rawValue, forKey: "theme") } }
    @Published var chatFontSize: Double { didSet { d.set(chatFontSize, forKey: "chatFontSize") } }
    @Published var showPreview: Bool { didSet { g.set(showPreview, forKey: "showPreview") } }
    @Published var notifySound: Bool { didSet { g.set(notifySound, forKey: "notifySound") } }
    @Published var enterToSend: Bool { didSet { d.set(enterToSend, forKey: "enterToSend") } }

    private init() {
        let d = UserDefaults.standard
        let g = Config.sharedDefaults
        ringtone = RingtoneChoice(rawValue: d.string(forKey: "ringtone") ?? "") ?? .classic
        vibration = VibrationMode(rawValue: d.string(forKey: "vibration") ?? "") ?? .continuous
        lowDataCalls = d.bool(forKey: "lowDataCalls")
        theme = ThemeChoice(rawValue: d.string(forKey: "theme") ?? "") ?? .system
        let fs = d.double(forKey: "chatFontSize")
        chatFontSize = fs == 0 ? 16 : fs
        showPreview = g.object(forKey: "showPreview") as? Bool ?? true
        notifySound = g.object(forKey: "notifySound") as? Bool ?? true
        enterToSend = d.bool(forKey: "enterToSend")
    }

    // MARK: ringtone preview
    private var player: AVAudioPlayer?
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
    }
}
