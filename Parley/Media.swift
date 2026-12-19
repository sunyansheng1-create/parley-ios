import Foundation
import SwiftUI
import UIKit
import AVFoundation
import Photos

// MARK: - Image compression

enum ImageCompressor {
    /// Downscale (long edge <= maxSide) and re-encode as JPEG. GIFs are left untouched.
    /// Returns nil when nothing should change.
    static func compress(_ data: Data, maxSide: CGFloat = 1600, quality: CGFloat = 0.72) -> Data? {
        // GIF / animated images keep their original bytes.
        if data.starts(with: [0x47, 0x49, 0x46]) { return nil }
        guard let img = UIImage(data: data) else { return nil }
        let px = CGSize(width: img.size.width * img.scale, height: img.size.height * img.scale)
        let longest = max(px.width, px.height)
        let ratio = longest > maxSide ? maxSide / longest : 1
        let target = CGSize(width: (px.width * ratio).rounded(), height: (px.height * ratio).rounded())
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        fmt.opaque = true
        let out = UIGraphicsImageRenderer(size: target, format: fmt).jpegData(withCompressionQuality: quality) { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: target))
            img.draw(in: CGRect(origin: .zero, size: target))   // also bakes in EXIF orientation
        }
        return out
    }
}

// MARK: - System share sheet / save

@MainActor
enum ShareHelper {
    static func present(_ items: [Any]) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var top = root
        while let p = top.presentedViewController { top = p }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        top.present(vc, animated: true)
    }

    static func saveToPhotos(fileURL: URL) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        return await withCheckedContinuation { cont in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
            }, completionHandler: { ok, _ in cont.resume(returning: ok) })
        }
    }
}

// MARK: - Links

enum Linkify {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func urls(in s: String) -> [URL] {
        guard let d = detector else { return [] }
        let ns = s as NSString
        return d.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { $0.url }
    }

    static func attributed(_ s: String, own: Bool) -> AttributedString {
        let ns = NSMutableAttributedString(string: s)
        if let d = detector {
            for m in d.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
                if let u = m.url { ns.addAttribute(.link, value: u, range: m.range) }
            }
        }
        var a = AttributedString(ns)
        for run in a.runs where run.link != nil {
            a[run.range].underlineStyle = .single
            a[run.range].foregroundColor = own ? .white : .blue
        }
        return a
    }
}

// MARK: - Voice recording (hold to talk)

@MainActor
final class VoiceRecorder: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var elapsed: TimeInterval = 0
    @Published var willCancel = false
    @Published var level: Float = 0

    var onLimit: (() -> Void)?
    static let maxDuration: TimeInterval = 120

    private var rec: AVAudioRecorder?
    private var timer: Timer?
    private var levels: [Float] = []
    private(set) var url: URL?

    static var hasPermission: Bool { AVAudioApplication.shared.recordPermission == .granted }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    @discardableResult
    func start() -> Bool {
        guard !isRecording else { return false }
        guard AVAudioApplication.shared.recordPermission == .granted else { return false }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = dir.appendingPathComponent("voice.m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 24000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32000,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ]
            let r = try AVAudioRecorder(url: f, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else { return false }
            rec = r; url = f
            levels = []; elapsed = 0; willCancel = false; isRecording = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            return true
        } catch {
            return false
        }
    }

    private func tick() {
        guard let r = rec, isRecording else { return }
        r.updateMeters()
        let p = r.averagePower(forChannel: 0)            // -160...0 dB
        let v = max(0, min(1, (p + 50) / 50))
        level = v
        levels.append(v)
        elapsed = r.currentTime
        if elapsed >= Self.maxDuration {
            onLimit?()
        }
    }

    struct Result { let url: URL; let duration: TimeInterval; let waveform: [Float] }

    /// Stops recording. Returns the file when `keep` is true.
    func finish(keep: Bool) -> Result? {
        guard isRecording, let r = rec else { return nil }
        let dur = r.currentTime
        r.stop()
        timer?.invalidate(); timer = nil
        isRecording = false; level = 0
        rec = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard keep, let u = url else {
            if let u = url { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }   // cancelled take
            return nil
        }
        // Downsample to at most 64 bars, values 0...1.
        let bars = 64
        var wave: [Float] = []
        if !levels.isEmpty {
            let step = max(1, Double(levels.count) / Double(bars))
            var i = 0.0
            while Int(i) < levels.count && wave.count < bars {
                let a = Int(i), b = min(levels.count, Int(i + step))
                let slice = levels[a..<max(b, a + 1)]
                wave.append(slice.reduce(0, +) / Float(slice.count))
                i += step
            }
        }
        return Result(url: u, duration: dur, waveform: wave)
    }
}

// MARK: - Voice playback

@MainActor
final class VoicePlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = VoicePlayer()
    @Published var playingId: String?
    @Published var rate: Float = 1
    private var player: AVAudioPlayer?
    private var keep: AnyObject?

    /// 1x → 1.5x → 2x, applied immediately while a voice note is playing.
    func cycleRate() {
        rate = rate == 1 ? 1.5 : (rate == 1.5 ? 2 : 1)
        player?.rate = rate
    }

    func toggle(id: String, file: URL, handle: AnyObject?) -> String? {
        if playingId == id { stop(); return nil }
        stop()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            let p = try AVAudioPlayer(contentsOf: file)
            p.enableRate = true
            p.rate = rate
            p.delegate = self
            guard p.play() else { return "无法播放这条语音" }
            player = p; keep = handle; playingId = id
            return nil
        } catch {
            return "这条语音的格式暂不支持直接播放（可能来自网页版）。可长按消息使用“分享/存储”打开。"
        }
    }

    func stop() {
        let wasPlaying = player != nil
        player?.stop(); player = nil; keep = nil; playingId = nil
        // Give the audio session back so music / podcasts can resume (never touch it during a call).
        if wasPlaying, CallManager.shared.phase == .idle {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}
